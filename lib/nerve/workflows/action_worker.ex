defmodule Nerve.Workflows.ActionWorker do
  @moduledoc """
  The durable, window-guarded, cap-gated tick that advances one prospect's workflow
  (.docs/05, skill nerve-safe-outreach-action). At execution time it enforces, in
  order: not-paused → in-window (else snooze/cancel, NEVER fire late) → then hands
  off to `Workflows.run_step/3` which reserves the cap and dispatches via BrowserOps.
  `unique` keeps at most one pending/in-flight tick per prospect.
  """
  use Oban.Worker,
    queue: :browser_actions,
    max_attempts: 5,
    unique: [
      # 3 days, measured from the scheduled time — honors the per-prospect cadence.
      period: 259_200,
      timestamp: :scheduled_at,
      keys: [:prospect_id],
      fields: [:worker, :args],
      states: [:scheduled, :available, :executing, :retryable, :suspended]
    ]

  alias Nerve.{Tenancy, Prospects, Scheduler, Workflows}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"prospect_id" => pid, "tenant_id" => tid}}) do
    tenant = Tenancy.get_tenant!(tid)

    case Workflows.get_state(tenant, pid) do
      nil ->
        {:cancel, "no workflow state"}

      %{paused: true} ->
        {:cancel, "paused — resumes on approval, not on a tick"}

      state ->
        case Scheduler.window_status(tenant) do
          :closed_for_today ->
            {:cancel, "window closed — drop, never fire late"}

          {:wait, secs} ->
            {:snooze, secs}

          :open ->
            prospect = Prospects.get!(tenant, pid)
            Workflows.run_step(tenant, prospect, state)
        end
    end
  end

  # Exponential backoff + per-attempt jitter so retries across prospects desync.
  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}) do
    trunc(:math.pow(attempt, 4) + 15 + :rand.uniform(30) * attempt)
  end
end
