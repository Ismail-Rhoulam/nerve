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
        max_concurrency: 40,
        timeout: 10_000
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
