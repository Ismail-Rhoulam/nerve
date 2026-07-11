defmodule Nerve.Scheduler.Jobs.ResetDailyCaps do
  @moduledoc """
  Hourly cap-window backstop (.docs/05). Correctness is handled by the ActionCap's
  lazy local-calendar roll; this job runs hourly so the roll is applied — and the
  persisted counters + telemetry stay fresh — even for a tenant whose ActionCap saw
  no action across its local midnight. Run hourly (NOT one UTC tick) so it lands on
  each tenant's own midnight regardless of timezone.
  """
  use Oban.Worker, queue: :maintenance, max_attempts: 1

  alias Nerve.{Tenancy, LinkedIn, Scheduler}

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    for tenant <- Tenancy.list_active(), account <- LinkedIn.list_accounts(tenant) do
      Scheduler.daily_remaining(tenant.id, account.id)
    end

    :ok
  end
end
