defmodule Nerve.Scheduler.Jobs.ReconcileReservations do
  @moduledoc "Reconciles expired PostgreSQL action reservations after crashes or restarts."
  use Oban.Worker, queue: :maintenance, max_attempts: 3, unique: [period: 55]

  alias Nerve.{Scheduler, Tenancy}

  @impl Oban.Worker
  def perform(_job) do
    Enum.each(Tenancy.list_active(), fn tenant ->
      case Scheduler.reconcile_expired(tenant.id) do
        results when is_list(results) -> :ok
        {:error, reason} -> raise "reservation reconciliation failed: #{inspect(reason)}"
      end
    end)

    :ok
  end
end
