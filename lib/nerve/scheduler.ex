defmodule Nerve.Scheduler do
  @moduledoc """
  The safety scheduler facade (.docs/05). Two gates every action must pass before
  dispatch — both enforced centrally so no individual code path can bypass them:

    * `window_status/1` — the local 08:00–19:00 business-hours window. Out of window
      ⇒ drop/defer, never fire late.
    * `reserve/2` — the atomic ActionCap reservation (30/day, 20/week connections,
      warm-up ramp).
  """
  use Boundary,
    deps: [Nerve, Nerve.Repo, Nerve.Tenancy, Nerve.LinkedInAccounts],
    exports: [Supervisor, Window, ActionCap]

  alias Nerve.Scheduler.{ActionCap, Window}

  @connection_action :connection_request
  @daily_low_threshold 3
  @weekly_connection_low_threshold 2

  @doc "Atomic check-and-reserve of one action against the caps."
  defdelegate reserve(tenant_id, type), to: ActionCap

  @doc "Atomic check-and-reserve of one action against a specific LinkedIn account cap."
  defdelegate reserve_for_account(tenant, account, type), to: ActionCap, as: :reserve

  @doc "Remaining daily action budget for a tenant."
  defdelegate daily_remaining(tenant_id), to: ActionCap

  @doc "Remaining daily action budget for a specific LinkedIn account."
  defdelegate daily_remaining_for_account(tenant, account), to: ActionCap, as: :daily_remaining

  @doc "Operator-facing quota snapshot for daily and weekly LinkedIn action limits."
  defdelegate quota_snapshot(tenant_id), to: ActionCap

  @doc "Operator-facing quota snapshot for a specific LinkedIn account."
  defdelegate quota_snapshot_for_account(tenant, account), to: ActionCap, as: :quota_snapshot

  @doc "Operator-facing quota state with blocking and warning metadata."
  @spec quota_status(Ecto.UUID.t()) :: map()
  def quota_status(tenant_id) do
    snapshot = quota_snapshot(tenant_id)
    quota_status_from_snapshot(snapshot)
  end

  @doc "Operator-facing quota state for a specific LinkedIn account."
  @spec quota_status_for_account(Nerve.Tenancy.Tenant.t(), Nerve.LinkedInAccounts.Account.t()) ::
          map()
  def quota_status_for_account(tenant, account) do
    tenant
    |> quota_snapshot_for_account(account)
    |> quota_status_from_snapshot()
  end

  defp quota_status_from_snapshot(snapshot) do
    blocked_reason = quota_blocked_reason(snapshot)

    Map.merge(snapshot, %{
      blocked_reason: blocked_reason,
      daily_percent: quota_percent(snapshot.daily_used, snapshot.daily_cap),
      weekly_connection_percent:
        quota_percent(snapshot.weekly_connection_used, snapshot.weekly_connection_cap),
      status: quota_status_level(snapshot, blocked_reason),
      status_label: quota_status_label(snapshot, blocked_reason),
      warnings: quota_warnings(snapshot)
    })
  end

  @doc """
  Checks whether a single action is currently allowed without reserving budget.

  The real quota spend still happens in `reserve/2` immediately before dispatch.
  This pre-flight check keeps operator UI and workflow state from claiming an
  immediate action can start when the account is already capped.
  """
  @spec action_allowed?(Ecto.UUID.t(), atom()) :: :ok | {:error, :daily_cap | :weekly_cap}
  def action_allowed?(tenant_id, type) when is_binary(tenant_id) and is_atom(type) do
    tenant_id
    |> quota_snapshot()
    |> action_error(type)
  end

  @doc "Checks whether a single action is allowed for a specific LinkedIn account."
  @spec action_allowed_for_account(
          Nerve.Tenancy.Tenant.t(),
          Nerve.LinkedInAccounts.Account.t(),
          atom()
        ) ::
          :ok | {:error, :daily_cap | :weekly_cap}
  def action_allowed_for_account(tenant, account, type) when is_atom(type) do
    tenant
    |> quota_snapshot_for_account(account)
    |> action_error(type)
  end

  @doc "Business-hours window status for a tenant (or timezone)."
  defdelegate window_status(tenant_or_tz), to: Window, as: :status

  @doc """
  Adds randomized jitter (no fixed cadence — invariant #8) to a base time. Used by
  the action workers to schedule the next in-window action.
  """
  @spec jittered_at(DateTime.t(), non_neg_integer(), non_neg_integer()) :: DateTime.t()
  def jittered_at(%DateTime{} = base, min_s \\ 1_800, max_s \\ 5_400) do
    DateTime.add(base, Enum.random(min_s..max_s), :second)
  end

  defp action_error(%{daily_remaining: remaining}, _type) when remaining <= 0,
    do: {:error, :daily_cap}

  defp action_error(%{weekly_connection_remaining: remaining}, @connection_action)
       when remaining <= 0,
       do: {:error, :weekly_cap}

  defp action_error(_snapshot, _type), do: :ok

  defp quota_blocked_reason(%{daily_remaining: remaining}) when remaining <= 0, do: :daily_cap
  defp quota_blocked_reason(_snapshot), do: nil

  defp quota_status_level(_snapshot, :daily_cap), do: :blocked

  defp quota_status_level(%{daily_remaining: daily, weekly_connection_remaining: weekly}, nil)
       when daily <= @daily_low_threshold or weekly <= @weekly_connection_low_threshold,
       do: :watch

  defp quota_status_level(_snapshot, nil), do: :safe

  defp quota_status_label(_snapshot, :daily_cap), do: "Daily action quota reached"

  defp quota_status_label(%{weekly_connection_remaining: remaining}, nil) when remaining <= 0,
    do: "Connection quota reached"

  defp quota_status_label(%{daily_remaining: remaining}, nil)
       when remaining <= @daily_low_threshold,
       do: "Daily quota almost spent"

  defp quota_status_label(_snapshot, nil), do: "Safe to run"

  defp quota_warnings(snapshot) do
    []
    |> maybe_daily_warning(snapshot)
    |> maybe_weekly_connection_warning(snapshot)
    |> maybe_warmup_warning(snapshot)
    |> Enum.reverse()
  end

  defp maybe_daily_warning(warnings, %{daily_remaining: remaining}) when remaining <= 0 do
    [
      "Daily LinkedIn action cap is reached. New immediate workflow starts wait until tomorrow."
      | warnings
    ]
  end

  defp maybe_daily_warning(warnings, %{daily_remaining: remaining})
       when remaining <= @daily_low_threshold do
    ["Only #{remaining} daily LinkedIn actions left." | warnings]
  end

  defp maybe_daily_warning(warnings, _snapshot), do: warnings

  defp maybe_weekly_connection_warning(warnings, %{weekly_connection_remaining: remaining})
       when remaining <= 0 do
    [
      "Weekly connection-request cap is reached. Connect steps will wait for the next week."
      | warnings
    ]
  end

  defp maybe_weekly_connection_warning(warnings, %{weekly_connection_remaining: remaining})
       when remaining <= @weekly_connection_low_threshold do
    ["Only #{remaining} connection requests left this week." | warnings]
  end

  defp maybe_weekly_connection_warning(warnings, _snapshot), do: warnings

  defp maybe_warmup_warning(warnings, %{warmup_started_on: nil}), do: warnings

  defp maybe_warmup_warning(warnings, %{warmup_started_on: started_on}) do
    [
      "Warm-up active since #{Calendar.strftime(started_on, "%b %d")}; daily caps ramp gradually."
      | warnings
    ]
  end

  defp quota_percent(_used, 0), do: 0
  defp quota_percent(used, cap), do: min(100, round(used / cap * 100))
end
