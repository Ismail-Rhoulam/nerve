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
    deps: [Nerve, Nerve.Repo, Nerve.Tenancy],
    exports: [Supervisor, Window, ActionCap]

  alias Nerve.Scheduler.{ActionCap, Window}

  @doc "Atomic check-and-reserve of one action against the caps."
  defdelegate reserve(tenant_id, type), to: ActionCap

  @doc "Remaining daily action budget for a tenant."
  defdelegate daily_remaining(tenant_id), to: ActionCap

  @doc "Operator-facing quota snapshot for daily and weekly LinkedIn action limits."
  defdelegate quota_snapshot(tenant_id), to: ActionCap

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
end
