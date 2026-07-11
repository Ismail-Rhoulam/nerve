defmodule Nerve.Scheduler.ActionCapTest do
  @moduledoc """
  The cap invariants (.docs/05): 30/day and 20/week connections can NEVER be
  exceeded — not even under concurrent reservations from many workflows at once.
  Runs async: false so the on-demand ActionCap process can share the sandbox conn.
  """
  use Nerve.DataCase, async: false

  alias Nerve.Scheduler
  alias Nerve.Scheduler.Window
  alias Nerve.LinkedInAccounts

  test "daily cap of 30 holds under 100 concurrent reservations" do
    tenant = tenant_fixture()

    results =
      1..100
      |> Task.async_stream(fn _ -> Scheduler.reserve(tenant.id, :follow) end,
        max_concurrency: 40,
        timeout: 10_000
      )
      |> Enum.map(fn {:ok, r} -> r end)

    assert Enum.count(results, &(&1 == :ok)) == 30
    assert Enum.count(results, &(&1 == {:error, :daily_cap})) == 70
    assert Scheduler.daily_remaining(tenant.id) == 0
  end

  test "weekly connection sub-cap of 20 holds (and consumes daily budget)" do
    tenant = tenant_fixture()

    results = for _ <- 1..25, do: Scheduler.reserve(tenant.id, :connection_request)

    assert Enum.count(results, &(&1 == :ok)) == 20
    assert Enum.count(results, &(&1 == {:error, :weekly_cap})) == 5
  end

  test "quota_snapshot exposes daily and weekly budget state" do
    tenant = tenant_fixture()

    assert :ok = Scheduler.reserve(tenant.id, :follow)
    assert :ok = Scheduler.reserve(tenant.id, :connection_request)

    snapshot = Scheduler.quota_snapshot(tenant.id)

    assert snapshot.daily_cap == 30
    assert snapshot.daily_used == 2
    assert snapshot.daily_remaining == 28
    assert snapshot.weekly_connection_cap == 20
    assert snapshot.weekly_connection_used == 1
    assert snapshot.weekly_connection_remaining == 19
    assert snapshot.day
    assert snapshot.week_start
  end

  test "quota_status and action_allowed expose safe pre-flight decisions" do
    tenant = tenant_fixture()

    for _ <- 1..20, do: Scheduler.reserve(tenant.id, :connection_request)

    assert {:error, :weekly_cap} = Scheduler.action_allowed?(tenant.id, :connection_request)
    assert :ok = Scheduler.action_allowed?(tenant.id, :follow)

    status = Scheduler.quota_status(tenant.id)
    assert status.status == :watch
    assert status.status_label == "Connection quota reached"
    assert status.weekly_connection_remaining == 0
    assert Enum.any?(status.warnings, &String.contains?(&1, "Weekly connection-request cap"))

    for _ <- 1..10, do: Scheduler.reserve(tenant.id, :like)

    assert {:error, :daily_cap} = Scheduler.action_allowed?(tenant.id, :follow)

    status = Scheduler.quota_status(tenant.id)
    assert status.status == :blocked
    assert status.status_label == "Daily action quota reached"
    assert status.blocked_reason == :daily_cap
    assert status.daily_remaining == 0
  end

  test "warm-up ramp caps a brand-new account well below 30" do
    # warmup started today → week-1 ramp = 5 actions/day.
    tenant = tenant_fixture(%{warmup_started_on: Date.utc_today()})

    results = for _ <- 1..10, do: Scheduler.reserve(tenant.id, :like)
    assert Enum.count(results, &(&1 == :ok)) == 5
  end

  test "daily quotas are isolated per LinkedIn account inside one tenant" do
    tenant = tenant_fixture()
    default_account = LinkedInAccounts.default!(tenant)

    {:ok, second_account} =
      LinkedInAccounts.create_account(tenant, %{
        label: "Second operator",
        session_key: "second-operator"
      })

    for _ <- 1..30,
        do: assert(:ok = Scheduler.reserve_for_account(tenant, default_account, :like))

    assert Scheduler.daily_remaining_for_account(tenant, default_account) == 0
    assert Scheduler.daily_remaining_for_account(tenant, second_account) == 30
    assert :ok = Scheduler.reserve_for_account(tenant, second_account, :like)
  end

  test "weekly connection sub-caps are isolated per LinkedIn account" do
    tenant = tenant_fixture()
    default_account = LinkedInAccounts.default!(tenant)

    {:ok, second_account} =
      LinkedInAccounts.create_account(tenant, %{
        label: "Second connection sender",
        session_key: "second-connection-sender"
      })

    for _ <- 1..20,
        do:
          assert(
            :ok = Scheduler.reserve_for_account(tenant, default_account, :connection_request)
          )

    assert {:error, :weekly_cap} =
             Scheduler.reserve_for_account(tenant, default_account, :connection_request)

    assert :ok = Scheduler.reserve_for_account(tenant, second_account, :connection_request)

    assert Scheduler.quota_snapshot_for_account(tenant, default_account).weekly_connection_remaining ==
             0

    assert Scheduler.quota_snapshot_for_account(tenant, second_account).weekly_connection_remaining ==
             19
  end

  test "spent budget is persisted durably so it survives a restart" do
    tenant = tenant_fixture()
    account = LinkedInAccounts.default!(tenant)
    for _ <- 1..30, do: Scheduler.reserve(tenant.id, :like)
    assert Scheduler.daily_remaining(tenant.id) == 0

    # The budget is in Postgres, not just in the GenServer — so a crash/deploy that
    # respawns the coordinator reloads the spent count and does not grant a fresh 30.
    counters =
      Nerve.Tenancy.with_tenant(tenant, fn ->
        Nerve.Repo.get(Nerve.Scheduler.Counters, account.id)
      end)

    assert counters.daily_count == 30
  end

  test "business-hours window classifies inside/outside 08:00–19:00" do
    refute Window.open_at?(dt(7))
    assert Window.open_at?(dt(8))
    assert Window.open_at?(dt(18))
    refute Window.open_at?(dt(19))
  end

  defp dt(hour) do
    {:ok, d} = DateTime.new(~D[2026-06-19], Time.new!(hour, 0, 0), "Etc/UTC")
    d
  end
end
