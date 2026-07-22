defmodule Nerve.Scheduler.ActionCapTest do
  @moduledoc """
  The cap invariants (.docs/05): 30/day and 20/week connections can NEVER be
  exceeded — not even under concurrent reservations from many workflows at once.
  Runs async: false so the on-demand ActionCap process can share the sandbox conn.
  """
  use Nerve.DataCase, async: false

  alias Nerve.Scheduler
  alias Nerve.Scheduler.Window

  test "daily cap of 30 holds under 100 concurrent reservations" do
    tenant = tenant_fixture()
    account = linkedin_account_fixture(tenant)

    results =
      1..100
      |> Task.async_stream(fn _ -> Scheduler.reserve(tenant.id, account.id, :follow) end,
        max_concurrency: 4,
        timeout: 30_000
      )
      |> Enum.map(fn {:ok, r} -> r end)

    assert Enum.count(results, &(&1 == :ok)) == 30
    assert Enum.count(results, &(&1 == {:error, :daily_cap})) == 70
    assert Scheduler.daily_remaining(tenant.id, account.id) == 0
  end

  test "weekly connection sub-cap of 20 holds (and consumes daily budget)" do
    tenant = tenant_fixture()
    account = linkedin_account_fixture(tenant)

    results = for _ <- 1..25, do: Scheduler.reserve(tenant.id, account.id, :connection_request)

    assert Enum.count(results, &(&1 == :ok)) == 20
    assert Enum.count(results, &(&1 == {:error, :weekly_cap})) == 5
  end

  test "warm-up ramp caps a brand-new account well below 30" do
    # warmup started today → week-1 ramp = 5 actions/day.
    tenant = tenant_fixture()
    account = linkedin_account_fixture(tenant, %{warmup_started_on: Date.utc_today()})

    results = for _ <- 1..10, do: Scheduler.reserve(tenant.id, account.id, :like)
    assert Enum.count(results, &(&1 == :ok)) == 5
  end

  test "spent budget is persisted durably so it survives a restart" do
    tenant = tenant_fixture()
    account = linkedin_account_fixture(tenant)
    for _ <- 1..30, do: Scheduler.reserve(tenant.id, account.id, :like)
    assert Scheduler.daily_remaining(tenant.id, account.id) == 0

    # The budget is in Postgres, not just in the GenServer — so a crash/deploy that
    # respawns the coordinator reloads the spent count and does not grant a fresh 30.
    counters =
      Nerve.Tenancy.with_tenant(tenant, fn ->
        Nerve.Repo.get(Nerve.Scheduler.Counters, account.id)
      end)

    assert counters.daily_count == 30
  end

  test "reservation persistence failure rolls the counter back and fails closed" do
    tenant = tenant_fixture()
    account = linkedin_account_fixture(tenant)

    assert {:error, {:reservation_persistence_failed, :forced_insert_failure}} =
             Scheduler.reserve(tenant.id, account.id, :like,
               insert_reservation: fn _changeset -> {:error, :forced_insert_failure} end
             )

    assert Scheduler.daily_remaining(tenant.id, account.id) == 30
  end

  test "an expired pre-dispatch reservation is durably released after restart" do
    tenant = tenant_fixture()
    account = linkedin_account_fixture(tenant)
    now = DateTime.utc_now()

    assert :ok = Scheduler.reserve(tenant.id, account.id, :like, now: now)
    assert Scheduler.daily_remaining(tenant.id, account.id) == 29

    assert [_released] =
             Nerve.Scheduler.ActionCap.reconcile_expired(
               tenant.id,
               DateTime.add(now, 11, :minute)
             )

    assert Scheduler.daily_remaining(tenant.id, account.id) == 30
  end

  test "an old-day expiration never decrements the new-day counter" do
    tenant = tenant_fixture()
    account = linkedin_account_fixture(tenant, %{timezone: "Etc/UTC"})
    old = ~U[2026-07-19 23:59:00Z]
    new_day = ~U[2026-07-20 00:01:00Z]
    reconcile_at = ~U[2026-07-20 00:10:30Z]

    assert :ok = Scheduler.reserve(tenant.id, account.id, :like, now: old)
    assert :ok = Scheduler.reserve(tenant.id, account.id, :like, now: new_day)
    assert [_released] = Nerve.Scheduler.ActionCap.reconcile_expired(tenant.id, reconcile_at)

    counters = counters(tenant, account)
    assert counters.day == ~D[2026-07-20]
    assert counters.daily_count == 1
  end

  test "an old-week connection expiration never decrements the new-week counter" do
    tenant = tenant_fixture()
    account = linkedin_account_fixture(tenant, %{timezone: "Etc/UTC"})
    old = ~U[2026-07-19 23:59:00Z]
    new_week = ~U[2026-07-20 00:01:00Z]
    reconcile_at = ~U[2026-07-20 00:10:30Z]

    assert :ok = Scheduler.reserve(tenant.id, account.id, :connection_request, now: old)
    assert :ok = Scheduler.reserve(tenant.id, account.id, :connection_request, now: new_week)
    assert [_released] = Nerve.Scheduler.ActionCap.reconcile_expired(tenant.id, reconcile_at)

    counters = counters(tenant, account)
    assert counters.week_start == ~D[2026-07-20]
    assert counters.weekly_conn_count == 1
  end

  test "concurrent reconciliation releases one expired reservation exactly once" do
    tenant = tenant_fixture()
    account = linkedin_account_fixture(tenant)
    now = DateTime.utc_now()

    assert :ok = Scheduler.reserve(tenant.id, account.id, :like, now: now)

    results =
      1..2
      |> Task.async_stream(
        fn _ ->
          Nerve.Scheduler.ActionCap.reconcile_expired(
            tenant.id,
            DateTime.add(now, 11, :minute)
          )
        end,
        max_concurrency: 2,
        timeout: 30_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.sum(Enum.map(results, &length/1)) == 1
    assert Scheduler.daily_remaining(tenant.id, account.id) == 30
  end

  test "business-hours window classifies inside/outside 08:00–19:00" do
    refute Window.open_at?(dt(7))
    assert Window.open_at?(dt(8))
    assert Window.open_at?(dt(18))
    refute Window.open_at?(dt(19))
  end

  test "a job after closing is deferred to the next local opening" do
    assert {:wait, seconds} = Window.decision("Etc/UTC", ~U[2026-06-19 19:15:00Z])
    assert seconds == 12 * 60 * 60 + 45 * 60
  end

  test "DST conversion preserves the account-local 08:00 to 19:00 window" do
    # New York has already moved to UTC-4 on this date: 12:30Z is 08:30 local.
    assert {:open, deadline} =
             Window.decision("America/New_York", ~U[2026-03-09 12:30:00Z])

    assert deadline == ~U[2026-03-09 23:00:00Z]
  end

  test "invalid timezones fail closed" do
    assert {:error, :invalid_timezone} =
             Window.decision("Not/A-Timezone", ~U[2026-06-19 12:00:00Z])
  end

  defp dt(hour) do
    {:ok, d} = DateTime.new(~D[2026-06-19], Time.new!(hour, 0, 0), "Etc/UTC")
    d
  end

  defp counters(tenant, account) do
    Nerve.Tenancy.with_tenant(tenant, fn ->
      Nerve.Repo.get!(Nerve.Scheduler.Counters, account.id)
    end)
  end
end
