defmodule Nerve.Scheduler.ActionCap do
  @moduledoc """
  The authoritative per-LinkedIn-account action-cap coordinator (.docs/05).

  A single GenServer per LinkedIn account serializes every action so
  check-and-reserve is atomic for that identity:

    * hard daily cap: 30 actions, ramped during warm-up;
    * weekly connection-request sub-cap: 20.

  Counters are persisted to Postgres so caps survive restarts. Day/week windows
  roll on the LinkedIn account timezone, falling back to the tenant timezone.
  """
  use GenServer

  alias Nerve.{LinkedInAccounts, Repo, Tenancy}
  alias Nerve.LinkedInAccounts.Account
  alias Nerve.Scheduler.Counters
  alias Nerve.Tenancy.Tenant

  @hard_daily_cap 30
  @weekly_conn_cap 20
  @connection_action :connection_request

  # --- Public API ------------------------------------------------------------

  @doc """
  Atomically reserves one action of `type` for the tenant's default LinkedIn
  account. Kept for existing workflow/UI callers.
  """
  @spec reserve(Ecto.UUID.t(), atom()) :: :ok | {:error, :daily_cap | :weekly_cap | term()}
  def reserve(tenant_id, type) when is_binary(tenant_id) and is_atom(type) do
    with {:ok, {tenant, account}} <- default_account_for(tenant_id) do
      reserve(tenant, account, type)
    end
  end

  @doc "Atomically reserves one action of `type` for a specific LinkedIn account."
  @spec reserve(Tenant.t(), Account.t(), atom()) :: :ok | {:error, :daily_cap | :weekly_cap}
  def reserve(%Tenant{} = tenant, %Account{} = account, type) when is_atom(type) do
    tenant
    |> ensure_started(account)
    |> GenServer.call({:reserve, type})
  end

  @doc "Remaining daily budget for the tenant's default LinkedIn account."
  @spec daily_remaining(Ecto.UUID.t()) :: non_neg_integer()
  def daily_remaining(tenant_id) do
    with {:ok, {tenant, account}} <- default_account_for(tenant_id) do
      daily_remaining(tenant, account)
    else
      _ -> 0
    end
  end

  @doc "Remaining daily budget for a specific LinkedIn account."
  @spec daily_remaining(Tenant.t(), Account.t()) :: non_neg_integer()
  def daily_remaining(%Tenant{} = tenant, %Account{} = account) do
    tenant
    |> ensure_started(account)
    |> GenServer.call(:daily_remaining)
  end

  @doc "Current quota snapshot for the tenant's default LinkedIn account."
  @spec quota_snapshot(Ecto.UUID.t()) :: map()
  def quota_snapshot(tenant_id) do
    with {:ok, {tenant, account}} <- default_account_for(tenant_id) do
      quota_snapshot(tenant, account)
    else
      {:error, reason} -> %{error: reason}
    end
  end

  @doc "Current quota snapshot for a specific LinkedIn account."
  @spec quota_snapshot(Tenant.t(), Account.t()) :: map()
  def quota_snapshot(%Tenant{} = tenant, %Account{} = account) do
    tenant
    |> ensure_started(account)
    |> GenServer.call(:quota_snapshot)
  end

  def child_spec({tenant_id, linkedin_account_id}) do
    %{
      id: {__MODULE__, linkedin_account_id},
      start: {__MODULE__, :start_link, [{tenant_id, linkedin_account_id}]},
      restart: :transient
    }
  end

  def start_link({tenant_id, linkedin_account_id}) do
    GenServer.start_link(__MODULE__, {tenant_id, linkedin_account_id},
      name: via(linkedin_account_id)
    )
  end

  defp ensure_started(%Tenant{} = tenant, %Account{} = account) do
    case Registry.lookup(Nerve.Scheduler.Registry, account.id) do
      [{pid, _}] ->
        pid

      [] ->
        case DynamicSupervisor.start_child(
               Nerve.Scheduler.DynamicSupervisor,
               {__MODULE__, {tenant.id, account.id}}
             ) do
          {:ok, pid} -> pid
          {:error, {:already_started, pid}} -> pid
        end
    end
  end

  defp via(linkedin_account_id),
    do: {:via, Registry, {Nerve.Scheduler.Registry, linkedin_account_id}}

  # --- Server ----------------------------------------------------------------

  @impl true
  def init({tenant_id, linkedin_account_id}) do
    tenant = Tenancy.get_tenant!(tenant_id)
    account = LinkedInAccounts.get!(tenant, linkedin_account_id)
    counters = load_counters(tenant, account)
    {:ok, roll(%{tenant: tenant, account: account, counters: counters})}
  end

  @impl true
  def handle_call({:reserve, type}, _from, state) do
    state = state |> refresh_warmup() |> roll()
    %{tenant: tenant, account: account, counters: counters} = state

    cond do
      counters.daily_count >= daily_cap(state, counters.day) ->
        {:reply, {:error, :daily_cap}, state}

      type == @connection_action and counters.weekly_conn_count >= @weekly_conn_cap ->
        {:reply, {:error, :weekly_cap}, state}

      true ->
        counters =
          counters
          |> Map.update!(:daily_count, &(&1 + 1))
          |> maybe_inc_weekly(type)

        persist(tenant, account, counters)
        {:reply, :ok, %{state | counters: counters}}
    end
  end

  def handle_call(:daily_remaining, _from, state) do
    state = roll(state)
    counters = state.counters
    cap = daily_cap(state, counters.day)
    {:reply, max(0, cap - counters.daily_count), state}
  end

  def handle_call(:quota_snapshot, _from, state) do
    state = state |> refresh_warmup() |> roll()
    %{account: account, counters: counters} = state
    cap = daily_cap(state, counters.day)

    snapshot = %{
      linkedin_account_id: account.id,
      linkedin_account_label: account.label,
      linkedin_account_status: account.status,
      day: counters.day,
      daily_cap: cap,
      daily_used: counters.daily_count,
      daily_remaining: max(0, cap - counters.daily_count),
      week_start: counters.week_start,
      weekly_connection_cap: @weekly_conn_cap,
      weekly_connection_used: counters.weekly_conn_count,
      weekly_connection_remaining: max(0, @weekly_conn_cap - counters.weekly_conn_count),
      warmup_started_on: warmup_started_on(state)
    }

    {:reply, snapshot, state}
  end

  # --- Internals -------------------------------------------------------------

  defp default_account_for(tenant_id) do
    tenant = Tenancy.get_tenant!(tenant_id)

    case LinkedInAccounts.default(tenant) do
      {:ok, account} -> {:ok, {tenant, account}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp maybe_inc_weekly(counters, @connection_action),
    do: Map.update!(counters, :weekly_conn_count, &(&1 + 1))

  defp maybe_inc_weekly(counters, _type), do: counters

  # If warm-up is configured after this coordinator spawned, re-read while the
  # account still has no warm-up date so the ramp cannot be skipped.
  defp refresh_warmup(%{account: %{warmup_started_on: nil} = account, tenant: tenant} = state) do
    tenant = Tenancy.get_tenant!(tenant.id)
    account = LinkedInAccounts.get!(tenant, account.id)
    %{state | tenant: tenant, account: account}
  end

  defp refresh_warmup(state), do: state

  defp roll(state) do
    today = local_today(state)
    week_start = Date.beginning_of_week(today)

    counters =
      state.counters
      |> reset_if_new_day(today)
      |> reset_if_new_week(week_start)

    %{state | counters: counters}
  end

  defp reset_if_new_day(counters, today) do
    if counters.day == today,
      do: counters,
      else: %{counters | day: today, daily_count: 0}
  end

  defp reset_if_new_week(counters, week_start) do
    if counters.week_start == week_start,
      do: counters,
      else: %{counters | week_start: week_start, weekly_conn_count: 0}
  end

  defp daily_cap(state, today) do
    case warmup_started_on(state) do
      nil -> @hard_daily_cap
      started -> ramp_cap(started, today)
    end
  end

  defp ramp_cap(started, today) do
    case Date.diff(today, started) do
      d when d < 0 -> @hard_daily_cap
      d when d < 7 -> 5
      d when d < 14 -> 10
      d when d < 21 -> 20
      d when d < 28 -> 25
      _ -> @hard_daily_cap
    end
  end

  defp warmup_started_on(%{account: %{warmup_started_on: %Date{} = started}}), do: started
  defp warmup_started_on(%{tenant: %{warmup_started_on: %Date{} = started}}), do: started
  defp warmup_started_on(_state), do: nil

  defp local_today(%{account: account, tenant: tenant}) do
    tz = account.timezone || tenant.timezone

    case DateTime.now(tz, Tz.TimeZoneDatabase) do
      {:ok, dt} -> DateTime.to_date(dt)
      _ -> Date.utc_today()
    end
  end

  defp load_counters(tenant, account) do
    Tenancy.with_tenant(tenant, fn ->
      case Repo.get(Counters, account.id) do
        nil ->
          %Counters{
            tenant_id: tenant.id,
            linkedin_account_id: account.id,
            day: nil,
            week_start: nil
          }

        counters ->
          counters
      end
    end)
  end

  defp persist(tenant, account, %Counters{} = counters) do
    attrs =
      counters
      |> Map.take([:day, :daily_count, :week_start, :weekly_conn_count])
      |> Map.put(:tenant_id, tenant.id)
      |> Map.put(:linkedin_account_id, account.id)

    Tenancy.with_tenant(tenant, fn ->
      %Counters{}
      |> Counters.changeset(attrs)
      |> Repo.insert(
        on_conflict:
          {:replace, [:day, :daily_count, :week_start, :weekly_conn_count, :updated_at]},
        conflict_target: :linkedin_account_id
      )
    end)
  end
end
