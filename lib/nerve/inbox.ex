defmodule Nerve.Inbox do
  @moduledoc "Account-scoped LinkedIn inbox synchronization and reply routing."
  use Boundary,
    deps: [
      Nerve,
      Nerve.Tenancy,
      Nerve.LinkedIn,
      Nerve.Campaigns,
      Nerve.Prospects,
      Nerve.Conversations,
      Nerve.Handoffs,
      Nerve.Events,
      Nerve.Scoring,
      Nerve.BrowserOps,
      Nerve.Workflows
    ],
    exports: [SyncWorker]

  alias Nerve.{
    Tenancy,
    LinkedIn,
    Campaigns,
    Prospects,
    Conversations,
    Handoffs,
    Events,
    Scoring,
    Workflows
  }

  alias Nerve.BrowserOps.Client
  alias Nerve.Tenancy.Tenant
  alias Nerve.LinkedIn.LinkedInAccount

  def sync_account(%Tenant{} = tenant, %LinkedInAccount{} = account) do
    case Client.sync_inbox(account.id, account.proxy_url) do
      {:ok, %{"ok" => true, "messages" => messages}} ->
        results = Enum.map(messages, &route_message(tenant, account, &1))
        {:ok, results}

      {:ok, %{"reauth_required" => true, "session_health" => health}} ->
        LinkedIn.pause_account(tenant, account, "session_#{health}")
        {:error, {:reauth_required, health}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp route_message(tenant, account, message) do
    prospect_ref = Tenancy.prospect_ref(tenant, message["participant_profile_url"])

    with prospect when not is_nil(prospect) <- Prospects.get_by_ref(tenant, prospect_ref),
         campaign when not is_nil(campaign) <- active_campaign(tenant, account.id),
         {:ok, conversation} <-
           Conversations.get_or_create(tenant, %{
             prospect_id: prospect.id,
             campaign_id: campaign.id,
             linkedin_account_id: account.id
           }),
         {:ok, %{message: stored}} <- record_inbound(tenant, conversation, message) do
      # Core invariant (.docs/02): an inbound reply IMMEDIATELY cancels pending
      # automation, regardless of whether it matches a handoff signal. Do this first,
      # before the (possibly slow) LLM handoff classification, so no scheduled action
      # fires in the gap.
      Workflows.halt_for_reply(tenant, prospect.id)

      Events.append(%{
        tenant: tenant,
        prospect_ref: prospect.prospect_ref,
        campaign_id: campaign.id,
        event_type: "message_replied",
        payload: %{"direction" => "inbound"},
        fit_score: prospect.fit_score,
        warmth_score: prospect.warmth_score
      })

      Scoring.score_warmth(tenant, prospect)

      case Handoffs.evaluate_reply(tenant, stored.body) do
        {:match, signal, decision} ->
          Handoffs.trigger(tenant, conversation, stored, signal, decision)

        :no_match ->
          {:ok, :no_handoff}
      end
    else
      nil ->
        {:ignored, :unknown_prospect_or_campaign}

      {:error,
       %Ecto.Changeset{errors: [tenant_id: {_message, [constraint: :unique, constraint_name: _]}]}} ->
        {:ignored, :duplicate}

      {:error, %Ecto.Changeset{} = changeset} ->
        if Enum.any?(changeset.errors, fn {_field, {_message, opts}} ->
             opts[:constraint] == :unique
           end),
           do: {:ignored, :duplicate},
           else: {:error, changeset}

      error ->
        error
    end
  end

  defp record_inbound(tenant, conversation, message) do
    occurred_at =
      case DateTime.from_iso8601(message["occurred_at"] || "") do
        {:ok, datetime, _offset} -> datetime
        _ -> DateTime.utc_now()
      end

    Conversations.record_message(tenant, conversation, %{
      direction: "inbound",
      body: message["body"],
      external_ref: message["external_ref"],
      dedup_key: "linkedin:#{message["external_ref"]}",
      status: "received",
      occurred_at: occurred_at
    })
  end

  defp active_campaign(tenant, account_id) do
    tenant
    |> Campaigns.list_campaigns()
    |> Enum.find(&(&1.linkedin_account_id == account_id and &1.status == "active"))
  end
end
