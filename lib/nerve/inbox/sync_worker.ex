defmodule Nerve.Inbox.SyncWorker do
  @moduledoc "Periodically synchronizes inbound messages for every healthy account."
  use Oban.Worker, queue: :outreach, max_attempts: 3, unique: [period: 240]
  alias Nerve.{Tenancy, LinkedIn, Inbox}

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    for tenant <- Tenancy.list_active(),
        account <- LinkedIn.list_accounts(tenant),
        account.status == "active" do
      Inbox.sync_account(tenant, account)
    end

    :ok
  end
end
