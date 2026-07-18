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
      Nerve.Suppressions,
      Nerve.Workflows
    ],
    exports: [SyncWorker]

  alias Nerve.{
    Campaigns,
    Conversations,
    Events,
    Handoffs,
    LinkedIn,
    Prospects,
    Scoring,
    Suppressions,
    Tenancy,
    Workflows
  }

  alias Nerve.BrowserOps.Client
  alias Nerve.LinkedIn.LinkedInAccount
  alias Nerve.Tenancy.Tenant

  def sync_account(%Tenant{} = tenant, %LinkedInAccount{} = account) do
    with {:ok, %{account: current, assignment: assignment}} <-
           LinkedIn.connection_snapshot(tenant, account),
         {:ok, proxy_url} <- LinkedIn.proxy_endpoint(tenant, current.id),
         {:ok, storage_state} <- Jason.decode(current.session_state) do
      request_sync(tenant, current, assignment, proxy_url, storage_state)
    else
      {:error, %Jason.DecodeError{}} ->
        LinkedIn.require_reauth(tenant, account, "invalid_session_state")
        {:error, {:reauth_required, "invalid_session_state"}}

      {:error, reason} ->
        LinkedIn.pause_account(tenant, account, to_string(reason))
        {:error, {:connection_not_verified, reason}}
    end
  end

  defp request_sync(tenant, account, assignment, proxy_url, storage_state) do
    case Client.sync_inbox(
           account.id,
           proxy_url,
           storage_state,
           account.locale,
           account.timezone,
           account.connection_version,
           assignment.verified_egress_ip,
           assignment.verified_fingerprint
         ) do
      {:ok, %{"ok" => true, "messages" => messages, "storage_state" => refreshed} = body} ->
        persist_sync(tenant, account, messages, refreshed, body)

      {:ok, %{"reauth_required" => true, "session_health" => health}} ->
        LinkedIn.pause_account(tenant, account, "session_#{health}")
        {:error, {:reauth_required, health}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp persist_sync(tenant, account, messages, refreshed, body) do
    evidence = %{
      "connection_version" => body["connection_version"],
      "egress_ip" => body["egress_ip"],
      "egress_timezone" => body["egress_timezone"],
      "proxy_fingerprint" => body["proxy_fingerprint"]
    }

    case LinkedIn.refresh_verified_connection(tenant, account, refreshed, evidence) do
      {:ok, updated_account} ->
        results = Enum.map(messages, &route_message(tenant, updated_account, &1))

        case Enum.filter(results, &match?({:error, _}, &1)) do
          [] -> {:ok, results}
          errors -> {:error, {:message_routing_failed, errors}}
        end

      {:error, reason} ->
        LinkedIn.pause_account(tenant, account, "session_persistence_failed")
        {:error, {:session_persistence_failed, reason}}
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

      case Suppressions.classify(stored.body) do
        {:suppress, reason, phrase} ->
          with {:ok, _suppression} <-
                 Suppressions.suppress(tenant, prospect.id, %{
                   reason: reason,
                   source_message_id: stored.id,
                   matched_phrase: phrase
                 }),
               :ok <- Workflows.halt_for_suppression(tenant, prospect.id),
               {:ok, _event} <- append_suppression_event(tenant, campaign, prospect, reason) do
            {:ok, :suppressed}
          end

        :continue ->
          case Handoffs.evaluate_reply(tenant, stored.body) do
            {:match, signal, decision} ->
              Handoffs.trigger(tenant, conversation, stored, signal, decision)

            :no_match ->
              {:ok, :no_handoff}
          end
      end
    else
      nil ->
        {:ignored, :unknown_prospect_or_campaign}

      {:error,
       %Ecto.Changeset{errors: [tenant_id: {_message, [constraint: :unique, constraint_name: _]}]}} ->
        {:ignored, :duplicate}

      {:error, %Ecto.Changeset{} = changeset} ->
        classify_message_error(changeset)

      error ->
        error
    end
  end

  defp classify_message_error(changeset) do
    if Enum.any?(changeset.errors, fn {_field, {_message, opts}} ->
         opts[:constraint] == :unique
       end),
       do: {:ignored, :duplicate},
       else: {:error, changeset}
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

  defp append_suppression_event(tenant, campaign, prospect, reason) do
    Events.append(%{
      tenant: tenant,
      prospect_ref: prospect.prospect_ref,
      campaign_id: campaign.id,
      event_type: "opt_out",
      payload: %{"scope" => "all_automation", "reason" => reason},
      fit_score: prospect.fit_score,
      warmth_score: prospect.warmth_score
    })
  end
end
