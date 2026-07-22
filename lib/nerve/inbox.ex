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
        results = Enum.map(messages, &process_message(tenant, updated_account, &1))

        case Enum.filter(results, &match?({:error, _}, &1)) do
          [] -> {:ok, results}
          errors -> {:error, {:message_routing_failed, errors}}
        end

      {:error, reason} ->
        LinkedIn.pause_account(tenant, account, "session_persistence_failed")
        {:error, {:session_persistence_failed, reason}}
    end
  end

  @doc "Stores or resumes one inbound message through the durable processing state machine."
  def process_message(tenant, account, message, opts \\ []) do
    prospect_ref = Tenancy.prospect_ref(tenant, message["participant_profile_url"])

    with prospect when not is_nil(prospect) <- Prospects.get_by_ref(tenant, prospect_ref),
         campaign when not is_nil(campaign) <- active_campaign(tenant, account.id),
         {:ok, conversation} <-
           Conversations.get_or_create(tenant, %{
             prospect_id: prospect.id,
             campaign_id: campaign.id,
             linkedin_account_id: account.id
           }),
         {:ok, stored} <- find_or_record_inbound(tenant, conversation, message) do
      resume_processing(tenant, campaign, prospect, conversation, stored, opts)
    else
      nil ->
        {:ignored, :unknown_prospect_or_campaign}

      {:error, %Ecto.Changeset{} = changeset} ->
        classify_message_error(changeset)

      error ->
        error
    end
  end

  defp resume_processing(tenant, campaign, prospect, conversation, stored, opts) do
    with {:ok, stored} <- Conversations.start_message_processing(tenant, stored.id),
         {:ok, stored} <-
           checkpoint(tenant, stored, "automation_halted", opts, fn ->
             Workflows.halt_for_reply(tenant, prospect.id)
           end),
         {:ok, stored} <-
           checkpoint(tenant, stored, "reply_event_recorded", opts, fn ->
             Events.append(%{
               tenant: tenant,
               event_id: deterministic_event_id(stored.id, "message_replied"),
               occurred_at: stored.occurred_at,
               prospect_ref: prospect.prospect_ref,
               campaign_id: campaign.id,
               event_type: "message_replied",
               payload: %{"direction" => "inbound"},
               fit_score: prospect.fit_score,
               warmth_score: prospect.warmth_score
             })
           end),
         current_prospect <- Prospects.get!(tenant, prospect.id),
         {:ok, stored} <-
           checkpoint(tenant, stored, "warmth_scored", opts, fn ->
             Scoring.score_warmth(tenant, current_prospect)
           end),
         {:ok, result} <- apply_reply_effects(tenant, campaign, prospect, conversation, stored),
         :ok <- run_boundary_hook(opts, :effects_applied),
         {:ok, stored} <-
           Conversations.advance_message_processing(tenant, stored.id, "effects_applied", %{
             processing_result: Atom.to_string(result)
           }),
         :ok <- run_boundary_hook(opts, :before_complete),
         {:ok, _completed} <-
           Conversations.advance_message_processing(tenant, stored.id, "completed", %{
             processing_result: Atom.to_string(result)
           }) do
      {:ok, result}
    else
      {:error, reason} = error ->
        Conversations.mark_message_processing_error(tenant, stored.id, reason)
        error
    end
  end

  defp checkpoint(tenant, message, target_state, opts, effect) do
    if processing_rank(message.processing_state) >= processing_rank(target_state) do
      {:ok, message}
    else
      with result <- effect.(),
           :ok <- normalize_effect(result),
           :ok <- run_boundary_hook(opts, String.to_existing_atom(target_state)),
           {:ok, updated} <-
             Conversations.advance_message_processing(tenant, message.id, target_state) do
        {:ok, updated}
      end
    end
  end

  defp apply_reply_effects(tenant, campaign, prospect, conversation, stored) do
    if processing_rank(stored.processing_state) >= processing_rank("effects_applied") do
      {:ok, String.to_existing_atom(stored.processing_result)}
    else
      do_apply_reply_effects(tenant, campaign, prospect, conversation, stored)
    end
  end

  defp do_apply_reply_effects(tenant, campaign, prospect, conversation, stored) do
    case Suppressions.classify(stored.body) do
      {:suppress, reason, phrase} ->
        with {:ok, _suppression} <-
               Suppressions.suppress(tenant, prospect.id, %{
                 reason: reason,
                 source_message_id: stored.id,
                 matched_phrase: phrase
               }),
             :ok <- Workflows.halt_for_suppression(tenant, prospect.id),
             {:ok, _event} <-
               append_suppression_event(tenant, campaign, prospect, stored, reason) do
          {:ok, :suppressed}
        end

      :continue ->
        case Handoffs.evaluate_reply(tenant, stored.body) do
          {:match, signal, decision} ->
            with {:ok, handoff} <-
                   Handoffs.trigger(tenant, conversation, stored, signal, decision),
                 {:ok, _event} <-
                   Events.append(%{
                     tenant: tenant,
                     event_id: deterministic_event_id(stored.id, "handoff_created"),
                     occurred_at: stored.occurred_at,
                     prospect_ref: prospect.prospect_ref,
                     campaign_id: campaign.id,
                     event_type: "handoff_created",
                     payload: %{
                       "severity" => signal.severity,
                       "signal_version" => "v#{signal.version}",
                       "new_case" => handoff.new?
                     }
                   }) do
              {:ok, :handed_off}
            end

          :no_match ->
            {:ok, :no_handoff}
        end
    end
  end

  defp find_or_record_inbound(tenant, conversation, message) do
    dedup_key = "linkedin:#{message["external_ref"]}"

    case record_inbound(tenant, conversation, message) do
      {:ok, %{message: stored}} ->
        {:ok, stored}

      {:error, %Ecto.Changeset{} = changeset} ->
        if duplicate_changeset?(changeset) do
          case Conversations.get_message_by_dedup(tenant, dedup_key) do
            nil -> {:error, :duplicate_message_not_found}
            stored -> {:ok, stored}
          end
        else
          {:error, changeset}
        end
    end
  end

  defp classify_message_error(changeset) do
    if duplicate_changeset?(changeset),
      do: {:error, :duplicate_message_not_found},
      else: {:error, changeset}
  end

  defp duplicate_changeset?(changeset) do
    Enum.any?(changeset.errors, fn {_field, {_message, opts}} ->
      opts[:constraint] == :unique
    end)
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

  defp append_suppression_event(tenant, campaign, prospect, message, reason) do
    Events.append(%{
      tenant: tenant,
      event_id: deterministic_event_id(message.id, "opt_out"),
      occurred_at: message.occurred_at,
      prospect_ref: prospect.prospect_ref,
      campaign_id: campaign.id,
      event_type: "opt_out",
      payload: %{"scope" => "all_automation", "reason" => reason},
      fit_score: prospect.fit_score,
      warmth_score: prospect.warmth_score
    })
  end

  defp normalize_effect(:ok), do: :ok
  defp normalize_effect({:ok, _value}), do: :ok
  defp normalize_effect({:error, reason}), do: {:error, reason}

  defp run_boundary_hook(opts, boundary) do
    case Keyword.get(opts, :after_boundary) do
      hook when is_function(hook, 1) -> hook.(boundary)
      _ -> :ok
    end
  end

  defp deterministic_event_id(message_id, event_type) do
    <<uuid::binary-size(16), _rest::binary>> =
      :crypto.hash(:sha256, "#{message_id}:#{event_type}")

    Ecto.UUID.load!(uuid)
  end

  defp processing_rank("stored"), do: 0
  defp processing_rank("automation_halted"), do: 1
  defp processing_rank("reply_event_recorded"), do: 2
  defp processing_rank("warmth_scored"), do: 3
  defp processing_rank("effects_applied"), do: 4
  defp processing_rank("completed"), do: 5
end
