defmodule Nerve.Workflows.ActionWorker do
  @moduledoc "Durable execution of one generation-checked workflow action."
  use Oban.Worker,
    queue: :browser_actions,
    max_attempts: 5

  alias Nerve.{Tenancy, Prospects, LinkedIn, Workflows, Scheduler}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"prospect_id" => prospect_id, "tenant_id" => tenant_id}}) do
    tenant = Tenancy.get_tenant!(tenant_id)

    case Workflows.get_state(tenant, prospect_id) do
      nil -> {:cancel, "workflow state missing"}
      %{paused: true} -> {:cancel, "workflow paused"}
      %{owner_type: "human"} -> {:cancel, "conversation is human-owned"}
      state -> run_open_state(tenant, state)
    end
  end

  defp run_open_state(tenant, state) do
    account = LinkedIn.get_account!(tenant, state.linkedin_account_id)

    case Scheduler.window_status(account) do
      :closed_for_today -> {:cancel, "account business window closed"}
      {:wait, seconds} -> {:snooze, seconds}
      :open -> Workflows.run_step(tenant, Prospects.get!(tenant, state.prospect_id), state)
    end
  end

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}),
    do: trunc(:math.pow(attempt, 4) + 15 + :rand.uniform(30) * attempt)
end
