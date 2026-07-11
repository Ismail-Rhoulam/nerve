defmodule Nerve.Inbox.SyncWorker do
  @moduledoc "Periodically synchronizes inbound messages for every healthy account."
  use Oban.Worker, queue: :outreach, max_attempts: 3, unique: [period: 240]
  require Logger
  alias Nerve.{Tenancy, LinkedIn, Inbox}

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    for tenant <- Tenancy.list_active(),
        account <- LinkedIn.list_accounts(tenant),
        account.status == "active" do
      sync_isolated(tenant, account)
    end

    :ok
  end

  # One account's failure must not abort inbound sync for every other tenant in the
  # run. Log the account id + exception type only (never the raw error, which could
  # carry message content) and continue.
  defp sync_isolated(tenant, account) do
    Inbox.sync_account(tenant, account)
  rescue
    error ->
      Logger.error("inbox sync raised for account #{account.id}: #{inspect(error.__struct__)}")

      {:error, :sync_isolated}
  end
end
