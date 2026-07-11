defmodule Nerve.CRM.SyncWorker do
  @moduledoc """
  Durable CRM sync worker.

  Manual UI sync and this worker share `Nerve.CRM.sync_prospect/3`, so state,
  audit events, retry behavior, and provider adapters stay in one place.
  """
  use Oban.Worker,
    queue: :crm_sync,
    max_attempts: 5,
    unique: [
      period: 86_400,
      keys: [:tenant_id, :prospect_id],
      fields: [:worker, :args],
      states: [:scheduled, :available, :executing, :retryable, :suspended]
    ]

  alias Nerve.{CRM, Prospects, Tenancy}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tid, "prospect_id" => pid}}) do
    tenant = Tenancy.get_tenant!(tid)
    prospect = Prospects.get!(tenant, pid)

    case CRM.sync_prospect(tenant, prospect, %{"source" => "crm_worker"}) do
      {:ok, _synced} ->
        :ok

      {:error, :not_sql} ->
        {:cancel, "prospect is not SQL-ready"}

      {:error, {:sync_failed, failed}} ->
        worker_failure(failed.crm_sync_error)

      {:error, reason} ->
        {:error, reason}
    end
  end

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}) do
    trunc(:math.pow(attempt, 4) + 30 + :rand.uniform(45) * attempt)
  end

  defp worker_failure("Missing " <> _ = reason), do: {:cancel, reason}
  defp worker_failure("Prospect has no contact fields" <> _ = reason), do: {:cancel, reason}
  defp worker_failure(reason) when is_binary(reason), do: {:error, reason}
  defp worker_failure(_reason), do: {:error, :crm_sync_failed}
end
