defmodule Nerve.Inbox.SyncWorker do
  @moduledoc "Fans out one retryable durable inbox job per active LinkedIn account."
  use Oban.Worker, queue: :outreach, max_attempts: 5, unique: [period: 240, fields: [:args]]

  alias Nerve.{Inbox, LinkedIn, Tenancy}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id, "account_id" => account_id}}) do
    tenant = Tenancy.get_tenant!(tenant_id)
    account = LinkedIn.get_account!(tenant, account_id)

    case Inbox.sync_account(tenant, account) do
      {:ok, _results} -> :ok
      {:error, reason} -> {:error, reason}
    end
  rescue
    error -> {:error, {:inbox_sync_exception, error.__struct__}}
  end

  def perform(%Oban.Job{}) do
    jobs =
      for tenant <- Tenancy.list_active(),
          account <- LinkedIn.list_accounts(tenant),
          account.status == "active" do
        new(%{tenant_id: tenant.id, account_id: account.id})
      end

    case Oban.insert_all(jobs) do
      inserted when is_list(inserted) -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
