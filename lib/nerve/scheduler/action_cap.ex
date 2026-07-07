defmodule Nerve.Scheduler.ActionCap do
  @moduledoc """
  The authoritative per-tenant action-cap coordinator (.docs/05). A single GenServer
  per tenant serializes every action so check-and-reserve is atomic across ALL of
  that tenant's prospect workflows — no code path can exceed the caps:

    * hard daily cap: **30** actions (ramped down during the 4-week warm-up);
    * weekly connection-request sub-cap: **20**.

  Counters are persisted to Postgres so caps survive restarts (a week-long workflow
  must not get a fresh budget on deploy). Day/week windows roll on the tenant's
  LOCAL calendar. This GenServer is the sole authoritative cap; Oban (OSS, no rate
  limiting) provides only durable scheduling + the never-fire-late window guard.
  """
  use GenServer

  alias Nerve.{Repo, Tenancy}
  alias Nerve.Scheduler.Counters

  @hard_daily_cap 30
  @weekly_conn_cap 20
  @connection_action :connection_request

  # --- Public API ------------------------------------------------------------

  @doc """
  Atomically reserves one action of `type` for the tenant. Returns `:ok` if within
  caps (and durably records it), or `{:error, :daily_cap | :weekly_cap}` if not.
  """
  @spec reserve(Ecto.UUID.t(), atom()) :: :ok | {:error, :daily_cap | :weekly_cap}
  def reserve(tenant_id, type) when is_binary(tenant_id) and is_atom(type) do
    tenant_id |> ensure_started() |> GenServer.call({:reserve, type})
  end

  @doc "Remaining daily budget for the tenant (for telemetry / the queue UI)."
  @spec daily_remaining(Ecto.UUID.t()) :: non_neg_integer()
  def daily_remaining(tenant_id) do
    tenant_id |> ensure_started() |> GenServer.call(:daily_remaining)
  end

  @doc "Current quota snapshot for operator UI surfaces."
  @spec quota_snapshot(Ecto.UUID.t()) :: map()
  def quota_snapshot(tenant_id) do
    tenant_id |> ensure_started() |> GenServer.call(:quota_snapshot)
  end

  def child_spec(tenant_id) do
    %{
      id: {__MODULE__, tenant_id},
      start: {__MODULE__, :start_link, [tenant_id]},
      restart: :transient
    }
  end

  def start_link(tenant_id) do
    GenServer.start_link(__MODULE__, tenant_id, name: via(tenant_id))
  end

  defp ensure_started(tenant_id) do
    case Registry.lookup(Nerve.Scheduler.Registry, tenant_id) do
      [{pid, _}] ->
        pid

      [] ->
        case DynamicSupervisor.start_child(
               Nerve.Scheduler.DynamicSupervisor,
               {__MODULE__, tenant_id}
             ) do
          {:ok, pid} -> pid
          {:error, {:already_started, pid}} -> pid
        end
    end
  end

  defp via(tenant_id), do: {:via, Registry, {Nerve.Scheduler.Registry, tenant_id}}

  # --- Server ----------------------------------------------------------------

  @impl true
  def init(tenant_id) do
    tenant = Tenancy.get_tenant!(tenant_id)
    counters = load_counters(tenant)
    {:ok, roll(%{tenant: tenant, counters: counters})}
  end

  @impl true
  def handle_call({:reserve, type}, _from, state) do
    state = state |> refresh_warmup() |> roll()
    %{tenant: tenant, counters: c} = state

    cond do
      c.daily_count >= daily_cap(tenant, c.day) ->
        {:reply, {:error, :daily_cap}, state}

      type == @connection_action and c.weekly_conn_count >= @weekly_conn_cap ->
        {:reply, {:error, :weekly_cap}, state}

      true ->
        c =
          c
          |> Map.update!(:daily_count, &(&1 + 1))
          |> maybe_inc_weekly(type)

        persist(tenant, c)
        {:reply, :ok, %{state | counters: c}}
    end
  end

  def handle_call(:daily_remaining, _from, state) do
    state = roll(state)
    %{tenant: tenant, counters: c} = state
    {:reply, max(0, daily_cap(tenant, c.day) - c.daily_count), state}
  end

  def handle_call(:quota_snapshot, _from, state) do
    state = state |> refresh_warmup() |> roll()
    %{tenant: tenant, counters: c} = state
    daily_cap = daily_cap(tenant, c.day)

    snapshot = %{
      day: c.day,
      daily_cap: daily_cap,
      daily_used: c.daily_count,
      daily_remaining: max(0, daily_cap - c.daily_count),
      week_start: c.week_start,
      weekly_connection_cap: @weekly_conn_cap,
      weekly_connection_used: c.weekly_conn_count,
      weekly_connection_remaining: max(0, @weekly_conn_cap - c.weekly_conn_count),
      warmup_started_on: tenant.warmup_started_on
    }

    {:reply, snapshot, state}
  end

  # --- Internals -------------------------------------------------------------

  defp maybe_inc_weekly(c, @connection_action), do: Map.update!(c, :weekly_conn_count, &(&1 + 1))
  defp maybe_inc_weekly(c, _type), do: c

  # The 4-week warm-up ramp must never be skipped (invariant #4). If this coordinator
  # was spawned before the tenant's warm-up date was set (e.g. by a telemetry poll),
  # the cached struct would have warmup_started_on: nil → full cap. Re-read it from
  # the DB while still nil so a later-set ramp date is picked up; once set, it sticks.
  defp refresh_warmup(%{tenant: %{warmup_started_on: nil} = tenant} = state) do
    %{state | tenant: Tenancy.get_tenant!(tenant.id)}
  end

  defp refresh_warmup(state), do: state

  # Lazily roll the daily/weekly windows on the tenant's LOCAL calendar.
  defp roll(%{tenant: tenant, counters: c} = state) do
    today = local_today(tenant)
    week_start = Date.beginning_of_week(today)

    c =
      c
      |> reset_if_new_day(today)
      |> reset_if_new_week(week_start)

    %{state | counters: c}
  end

  defp reset_if_new_day(c, today) do
    if c.day == today, do: c, else: %{c | day: today, daily_count: 0}
  end

  defp reset_if_new_week(c, week_start) do
    if c.week_start == week_start,
      do: c,
      else: %{c | week_start: week_start, weekly_conn_count: 0}
  end

  defp daily_cap(%{warmup_started_on: nil}, _today), do: @hard_daily_cap

  defp daily_cap(%{warmup_started_on: started}, today) do
    case Date.diff(today, started) do
      d when d < 0 -> @hard_daily_cap
      d when d < 7 -> 5
      d when d < 14 -> 10
      d when d < 21 -> 20
      d when d < 28 -> 25
      _ -> @hard_daily_cap
    end
  end

  defp local_today(%{timezone: tz}) do
    case DateTime.now(tz, Tz.TimeZoneDatabase) do
      {:ok, dt} -> DateTime.to_date(dt)
      _ -> Date.utc_today()
    end
  end

  defp load_counters(tenant) do
    Tenancy.with_tenant(tenant, fn ->
      case Repo.get(Counters, tenant.id) do
        nil -> %Counters{tenant_id: tenant.id, day: nil, week_start: nil}
        c -> c
      end
    end)
  end

  defp persist(tenant, %Counters{} = c) do
    attrs = Map.take(c, [:tenant_id, :day, :daily_count, :week_start, :weekly_conn_count])

    Tenancy.with_tenant(tenant, fn ->
      %Counters{}
      |> Counters.changeset(Map.put(attrs, :tenant_id, tenant.id))
      |> Repo.insert(
        on_conflict:
          {:replace, [:day, :daily_count, :week_start, :weekly_conn_count, :updated_at]},
        conflict_target: :tenant_id
      )
    end)
  end
end
