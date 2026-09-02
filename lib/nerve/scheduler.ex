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
    deps: [Nerve, Nerve.Repo, Nerve.Tenancy, Nerve.LinkedIn, Nerve.ActionAttempts],
    exports: [Supervisor, Window, ActionCap]

  alias Nerve.Scheduler.{ActionCap, Window}

  @doc "Atomic check-and-reserve of one action against the caps."
  def reserve(tenant_id, account_id, type, opts \\ []),
    do: ActionCap.reserve(tenant_id, account_id, type, opts)

  @doc "Remaining daily action budget for a tenant."
  defdelegate daily_remaining(tenant_id, account_id), to: ActionCap

  defdelegate release(tenant_id, action_attempt_id), to: ActionCap
  defdelegate consume(tenant_id, action_attempt_id), to: ActionCap
  defdelegate mark_unknown(tenant_id, action_attempt_id), to: ActionCap
  defdelegate authorize_reservation(tenant_id, action_attempt_id), to: ActionCap
  defdelegate reconcile_expired(tenant_id), to: ActionCap

  @doc "Business-hours window status for a tenant (or timezone)."
  defdelegate window_status(tenant_or_tz), to: Window, as: :status

  @doc "Returns either the final UTC mutation deadline or a durable deferral interval."
  defdelegate execution_window(account), to: Window, as: :decision

  @doc """
  Adds randomized jitter (no fixed cadence — invariant #8) to a base time. Used by
  the action workers to schedule the next in-window action.
  """
  @spec jittered_at(DateTime.t(), non_neg_integer(), non_neg_integer()) :: DateTime.t()
  def jittered_at(%DateTime{} = base, min_s \\ 1_800, max_s \\ 5_400) do
    DateTime.add(base, Enum.random(min_s..max_s), :second)
  end
end
