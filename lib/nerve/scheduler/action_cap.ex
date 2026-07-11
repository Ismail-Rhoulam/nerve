defmodule Nerve.Scheduler.ActionCap do
  @moduledoc "Atomic, persisted action caps scoped to one connected LinkedIn account."
  use GenServer

  alias Nerve.{Repo, Tenancy, LinkedIn}
  alias Nerve.Scheduler.Counters

  @hard_daily_cap 30
  @weekly_conn_cap 20

  def reserve(tenant_id, account_id, type)
      when is_binary(tenant_id) and is_binary(account_id) and is_atom(type) do
    ensure_started(tenant_id, account_id) |> GenServer.call({:reserve, type})
  end

  def daily_remaining(tenant_id, account_id) do
    ensure_started(tenant_id, account_id) |> GenServer.call(:daily_remaining)
  end

  def child_spec({tenant_id, account_id}) do
    %{
      id: {__MODULE__, account_id},
      start: {__MODULE__, :start_link, [{tenant_id, account_id}]},
      restart: :transient
    }
  end

  def start_link({tenant_id, account_id}) do
    GenServer.start_link(__MODULE__, {tenant_id, account_id}, name: via(account_id))
  end

  @impl true
  def init({tenant_id, account_id}) do
    tenant = Tenancy.get_tenant!(tenant_id)
    account = LinkedIn.get_account!(tenant, account_id)
    {:ok, roll(%{tenant: tenant, account: account, counters: load_counters(tenant, account_id)})}
  end

  @impl true
  def handle_call({:reserve, type}, _from, state) do
    state = refresh_account(state) |> roll()
    %{account: account, counters: counters} = state

    result =
      cond do
        account.status != "active" or account.health_status != "healthy" ->
          {:error, :account_unavailable}

        counters.daily_count >= daily_cap(account, counters.day) ->
          {:error, :daily_cap}

        type == :connection_request and counters.weekly_conn_count >= @weekly_conn_cap ->
          {:error, :weekly_cap}

        true ->
          :ok
      end

    case result do
      :ok ->
        updated = counters |> Map.update!(:daily_count, &(&1 + 1)) |> maybe_inc_weekly(type)
        persist(state.tenant, updated)
        {:reply, :ok, %{state | counters: updated}}

      error ->
        {:reply, error, state}
    end
  end

  def handle_call(:daily_remaining, _from, state) do
    state = refresh_account(state) |> roll()
    cap = daily_cap(state.account, state.counters.day)
    {:reply, max(0, cap - state.counters.daily_count), state}
  end

  defp ensure_started(tenant_id, account_id) do
    case Registry.lookup(Nerve.Scheduler.Registry, account_id) do
      [{pid, _}] ->
        pid

      [] ->
        case DynamicSupervisor.start_child(
               Nerve.Scheduler.DynamicSupervisor,
               {__MODULE__, {tenant_id, account_id}}
             ) do
          {:ok, pid} -> pid
          {:error, {:already_started, pid}} -> pid
        end
    end
  end

  defp via(account_id), do: {:via, Registry, {Nerve.Scheduler.Registry, account_id}}

  defp refresh_account(%{tenant: tenant, account: account} = state),
    do: %{state | account: LinkedIn.get_account!(tenant, account.id)}

  defp roll(%{account: account, counters: counters} = state) do
    today = local_today(account.timezone)
    week_start = Date.beginning_of_week(today)

    counters =
      if counters.day == today, do: counters, else: %{counters | day: today, daily_count: 0}

    counters =
      if counters.week_start == week_start,
        do: counters,
        else: %{counters | week_start: week_start, weekly_conn_count: 0}

    %{state | counters: counters}
  end

  defp daily_cap(%{warmup_started_on: nil}, _today), do: 5

  defp daily_cap(%{warmup_started_on: started}, today) do
    case Date.diff(today, started) do
      days when days < 7 -> 5
      days when days < 14 -> 10
      days when days < 21 -> 20
      days when days < 28 -> 25
      _ -> @hard_daily_cap
    end
  end

  defp local_today(timezone) do
    case DateTime.now(timezone, Tz.TimeZoneDatabase) do
      {:ok, datetime} -> DateTime.to_date(datetime)
      _ -> Date.utc_today()
    end
  end

  defp maybe_inc_weekly(counters, :connection_request),
    do: Map.update!(counters, :weekly_conn_count, &(&1 + 1))

  defp maybe_inc_weekly(counters, _type), do: counters

  defp load_counters(tenant, account_id) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.get(Counters, account_id) ||
        %Counters{linkedin_account_id: account_id, tenant_id: tenant.id}
    end)
  end

  defp persist(tenant, counters) do
    attrs =
      Map.take(counters, [
        :linkedin_account_id,
        :tenant_id,
        :day,
        :daily_count,
        :week_start,
        :weekly_conn_count
      ])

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
