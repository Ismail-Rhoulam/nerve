defmodule Nerve.BrowserOps do
  @moduledoc "Account-scoped, idempotent dispatch of atomic LinkedIn browser actions."
  use Boundary,
    deps: [
      Nerve,
      Nerve.Repo,
      Nerve.Tenancy,
      Nerve.Events,
      Nerve.Prospects,
      Nerve.LinkedIn,
      Nerve.Campaigns,
      Nerve.ActionAttempts,
      Nerve.Outreach,
      Nerve.Scheduler,
      Nerve.Scoring,
      Nerve.Suppressions,
      Nerve.Notifications
    ],
    exports: [Client]

  import Ecto.Query

  alias Nerve.{
    ActionAttempts,
    Events,
    LinkedIn,
    Notifications,
    Outreach,
    Repo,
    Scheduler,
    Scoring,
    Suppressions
  }

  alias Nerve.ActionAttempts.ActionAttempt
  alias Nerve.BrowserOps.AuthorizationToken
  alias Nerve.BrowserOps.Client
  alias Nerve.Campaigns.Campaign
  alias Nerve.LinkedIn.LinkedInAccount
  alias Nerve.LinkedIn.ProxyControl
  alias Nerve.Outreach.Draft
  alias Nerve.Prospects.Prospect
  alias Nerve.Suppressions.Suppression
  alias Nerve.Tenancy.Tenant

  @action_events %{
    "follow" => "followed",
    "like" => "post_liked",
    "comment" => "comment_posted",
    "connection_request" => "connection_sent",
    "message" => "message_sent"
  }

  @spec dispatch(
          Tenant.t(),
          LinkedInAccount.t(),
          Campaign.t(),
          Prospect.t(),
          atom() | String.t(),
          map(),
          keyword()
        ) ::
          {:ok, :done | :already_succeeded} | {:error, term()}
  def dispatch(tenant, account, campaign, prospect, action, params, opts \\ []) do
    action = to_string(action)
    key = Keyword.fetch!(opts, :idempotency_key)
    dry_run = Keyword.get(opts, :dry_run, false)

    request = %{
      key: key,
      params: params,
      dry_run: dry_run,
      execute_before: Keyword.get(opts, :execute_before),
      after_worker: Keyword.get(opts, :after_worker, fn _result -> :ok end)
    }

    case ActionAttempts.fetch_by_key(tenant, account.id, key) do
      {:ok, %{outcome: "succeeded"}} ->
        notify_safety(tenant, account, "duplicate_action_blocked", key)
        {:ok, :already_succeeded}

      _ ->
        dispatch_current(tenant, account, campaign, prospect, action, params, opts, request, key)
    end
  end

  defp dispatch_current(tenant, account, campaign, prospect, action, params, opts, request, key) do
    case reserve_dispatch(tenant, account, campaign, prospect, action, params, opts) do
      {:created, attempt} ->
        dispatch_reserved(tenant, attempt, request)

      {:existing, %{outcome: "reserved"} = attempt} ->
        dispatch_reserved(tenant, attempt, request)

      {:existing, %{outcome: "succeeded"}} ->
        notify_safety(tenant, account, "duplicate_action_blocked", key)
        {:ok, :already_succeeded}

      {:existing, %{outcome: "dispatched"} = attempt} ->
        reconcile_ambiguous_retry(tenant, attempt)

      {:existing, %{outcome: "outcome_unknown"} = attempt} ->
        {:error, {:reconciliation_required, attempt.id}}

      {:existing, attempt} ->
        {:error, {:attempt_already_resolved, String.to_atom(attempt.outcome)}}

      {:error, :linkedin_account_unavailable} ->
        {:error, :linkedin_account_unavailable}

      {:error, reason} ->
        if reason in [:daily_cap, :weekly_cap],
          do: notify_safety(tenant, account, "action_cap_blocked", "#{key}:#{reason}")

        {:error, reason}
    end
  end

  @doc "Revalidates and consumes the one-time authorization immediately before a browser mutation."
  def authorize_mutation(%Tenant{} = tenant, attempt_id) when is_binary(attempt_id) do
    with {:ok, attempt} <- ActionAttempts.fetch(tenant, attempt_id) do
      LinkedIn.with_locked_connection(tenant, attempt.linkedin_account_id, fn account,
                                                                              assignment ->
        stored_attempt =
          Repo.one!(
            from stored in ActionAttempt,
              where: stored.id == ^attempt.id,
              lock: "FOR UPDATE"
          )

        campaign =
          Repo.one!(
            from stored in Campaign,
              where: stored.id == ^stored_attempt.campaign_id,
              lock: "FOR UPDATE"
          )

        prospect =
          Repo.one!(
            from stored in Prospect,
              where: stored.id == ^stored_attempt.prospect_id,
              lock: "FOR UPDATE"
          )

        with :ok <- attempt_ready_for_mutation(stored_attempt),
             :ok <- execute_before(stored_attempt.execute_before),
             :ok <- account_window_open(account),
             :ok <- active_campaign(campaign),
             :ok <- eligible_prospect(prospect, stored_attempt.action_type),
             :ok <- not_suppressed_locked(prospect.id),
             :ok <- snapshot_versions(stored_attempt, account, campaign, prospect),
             :ok <- authorized_attempt_workflow(stored_attempt),
             :ok <- approved_attempt(campaign, stored_attempt),
             :ok <-
               LinkedIn.dispatch_connection_status(
                 account,
                 assignment,
                 stored_attempt.connection_version
               ),
             :ok <- Scheduler.authorize_reservation(tenant.id, stored_attempt.id),
             {:ok, _authorized} <- ActionAttempts.mark_authorized(tenant, stored_attempt) do
          :ok
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end
  end

  def authorize_token(token, attempt_id) when is_binary(attempt_id) do
    with {:ok, %{tenant_id: tenant_id, attempt_id: ^attempt_id}} <-
           AuthorizationToken.verify(token),
         {:ok, tenant} <- Nerve.Tenancy.fetch_tenant(tenant_id) do
      authorize_mutation(tenant, attempt_id)
    else
      _ -> {:error, :invalid_authorization_token}
    end
  end

  def emit_pool_telemetry do
    case Client.metrics() do
      {:ok, %{"queue_depth" => depth, "slot_utilization" => utilization}} ->
        :telemetry.execute(
          [:nerve, :browser_pool],
          %{queue_depth: depth, slot_utilization: utilization},
          %{}
        )

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  defp reserve_dispatch(tenant, account, campaign, prospect, action, params, opts) do
    LinkedIn.with_locked_connection(tenant, account.id, fn current, assignment ->
      current_campaign =
        Repo.one!(from stored in Campaign, where: stored.id == ^campaign.id, lock: "FOR UPDATE")

      current_prospect =
        Repo.one!(from stored in Prospect, where: stored.id == ^prospect.id, lock: "FOR UPDATE")

      with :ok <- active_campaign(current_campaign),
           :ok <- eligible_prospect(current_prospect, action),
           :ok <- not_suppressed(tenant, current_prospect.id),
           :ok <- expected_versions(current, current_campaign, current_prospect, opts),
           :ok <- authorized_workflow(current_prospect.id, action, opts),
           :ok <- approved_message(current_campaign, action, opts),
           :ok <-
             LinkedIn.dispatch_connection_status(
               current,
               assignment,
               account.connection_version
             ) do
        case create_or_find_attempt(
               tenant,
               current,
               current_campaign,
               current_prospect,
               action,
               Keyword.fetch!(opts, :idempotency_key),
               params,
               opts
             ) do
          {:created, attempt} ->
            case Scheduler.reserve(tenant.id, current.id, String.to_existing_atom(action),
                   action_attempt_id: attempt.id
                 ) do
              :ok -> {:created, attempt}
              {:error, reason} -> Repo.rollback(reason)
            end

          {:existing, attempt} ->
            {:existing, attempt}

          {:error, reason} ->
            Repo.rollback(reason)
        end
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp create_or_find_attempt(tenant, account, campaign, prospect, action, key, params, opts) do
    approval_draft_id = Keyword.get(opts, :approval_draft_id)

    attrs = %{
      linkedin_account_id: account.id,
      campaign_id: campaign.id,
      prospect_id: prospect.id,
      action_type: action,
      idempotency_key: key,
      request_params: redact_params(params),
      workflow_lock_version: Keyword.get(opts, :workflow_lock_version),
      campaign_version: campaign.authorization_version,
      prospect_version: prospect.safety_version,
      connection_version: account.connection_version,
      approval_draft_id: approval_draft_id,
      approval_version: Keyword.get(opts, :approval_version),
      execute_before: Keyword.get(opts, :execute_before),
      authorization_snapshot: %{
        "campaign_status" => campaign.status,
        "prospect_status" => prospect.status,
        "workflow_owner" => Keyword.get(opts, :workflow_owner),
        "workflow_stage" => Keyword.get(opts, :workflow_stage)
      }
    }

    case ActionAttempts.create_attempt(tenant, attrs) do
      {:ok, attempt} ->
        {:created, attempt}

      {:error, %Ecto.Changeset{}} ->
        case ActionAttempts.fetch_by_key(tenant, account.id, key) do
          {:ok, attempt} -> {:existing, attempt}
          :error -> {:error, :attempt_creation_failed}
        end
    end
  end

  defp dispatch_reserved(tenant, attempt, request) do
    case confirm_and_mark_dispatched(tenant, attempt) do
      {:ok, %{attempt: dispatched} = snapshot} ->
        execute_attempt(
          tenant,
          snapshot.account,
          snapshot.assignment,
          snapshot.prospect,
          dispatched.action_type,
          dispatched,
          request
        )

      {:error, reason} ->
        ActionAttempts.fail_reserved(tenant, attempt, reason)
        Scheduler.release(tenant.id, attempt.id)
        {:error, reason}
    end
  end

  defp confirm_and_mark_dispatched(tenant, attempt) do
    LinkedIn.with_locked_connection(tenant, attempt.linkedin_account_id, fn account, assignment ->
      stored_attempt =
        Repo.one!(
          from stored in ActionAttempt, where: stored.id == ^attempt.id, lock: "FOR UPDATE"
        )

      campaign =
        Repo.one!(
          from stored in Campaign,
            where: stored.id == ^stored_attempt.campaign_id,
            lock: "FOR UPDATE"
        )

      prospect =
        Repo.one!(
          from stored in Prospect,
            where: stored.id == ^stored_attempt.prospect_id,
            lock: "FOR UPDATE"
        )

      with :ok <- attempt_still_reserved(stored_attempt),
           :ok <- execute_before(stored_attempt.execute_before),
           :ok <- active_campaign(campaign),
           :ok <- eligible_prospect(prospect, stored_attempt.action_type),
           :ok <- not_suppressed(tenant, prospect.id),
           :ok <- snapshot_versions(stored_attempt, account, campaign, prospect),
           :ok <- authorized_attempt_workflow(stored_attempt),
           :ok <- approved_attempt(campaign, stored_attempt),
           :ok <-
             LinkedIn.dispatch_connection_status(
               account,
               assignment,
               stored_attempt.connection_version
             ),
           {:ok, dispatched} <- ActionAttempts.mark_dispatched(tenant, stored_attempt) do
        %{attempt: dispatched, account: account, assignment: assignment, prospect: prospect}
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      %{} = snapshot -> {:ok, snapshot}
      {:error, reason} -> {:error, reason}
    end
  end

  defp reconcile_ambiguous_retry(tenant, attempt) do
    {:ok, _attempt} =
      ActionAttempts.resolve(tenant, attempt, "outcome_unknown", %{
        error_reason: "retry encountered an unresolved dispatched attempt",
        external_evidence: %{"automatic_retry_blocked" => true}
      })

    Scheduler.mark_unknown(tenant.id, attempt.id)
    {:error, {:reconciliation_required, attempt.id}}
  end

  defp execute_attempt(
         tenant,
         account,
         assignment,
         prospect,
         action,
         attempt,
         request
       ) do
    with {:ok, proxy_url} <- ProxyControl.endpoint_for(tenant, account.id),
         {:ok, storage_state} <- Jason.decode(account.session_state),
         result <-
           Client.execute(%{
             action: action,
             user_id: account.id,
             linkedin_account_id: account.id,
             action_attempt_id: attempt.id,
             idempotency_key: request.key,
             params: worker_params(action, request.params, account, prospect),
             proxy_url: proxy_url,
             storage_state: storage_state,
             locale: account.locale,
             timezone_id: account.timezone,
             connection_version: account.connection_version,
             expected_egress_ip: assignment.verified_egress_ip,
             expected_proxy_fingerprint: assignment.verified_fingerprint,
             execute_before: attempt.execute_before,
             authorization_token: AuthorizationToken.sign(tenant.id, attempt.id),
             dry_run: request.dry_run
           }),
         :ok <- request.after_worker.(result) do
      case result do
        {:ok, response} ->
          resolve_response(tenant, account, assignment, prospect, action, attempt, response)

        {:error, {:transport, reason}} ->
          {:ok, _} =
            ActionAttempts.resolve(tenant, attempt, "outcome_unknown", %{
              error_reason: inspect(reason),
              external_evidence: %{"transport_response_missing" => true}
            })

          LinkedIn.pause_account(tenant, account, "action_outcome_unknown")
          Scheduler.mark_unknown(tenant.id, attempt.id)
          {:error, {:outcome_unknown, attempt.id}}

        {:error, {:http, _status, _body} = reason} ->
          # An UNEXPECTED worker status (not 200/409/502/422) is ambiguous: the click
          # may have landed. Fail closed — record outcome_unknown and pause the account
          # rather than treat it as a safe failure that would be auto-retried into a
          # possible duplicate mutation.
          {:ok, _} =
            ActionAttempts.resolve(tenant, attempt, "outcome_unknown", %{
              error_reason: inspect(reason),
              external_evidence: %{"unexpected_worker_status" => true}
            })

          LinkedIn.pause_account(tenant, account, "action_outcome_unknown")
          Scheduler.mark_unknown(tenant.id, attempt.id)
          {:error, {:outcome_unknown, attempt.id}}

        {:error, reason} ->
          {:ok, _} =
            ActionAttempts.resolve(tenant, attempt, "failed_safe", %{
              error_reason: inspect(reason)
            })

          Scheduler.release(tenant.id, attempt.id)

          {:error, reason}
      end
    else
      _ ->
        {:ok, _} =
          ActionAttempts.resolve(tenant, attempt, "failed_safe", %{
            error_reason: "invalid encrypted storageState"
          })

        LinkedIn.require_reauth(tenant, account, "invalid_session_state")
        Scheduler.release(tenant.id, attempt.id)
        {:error, {:reauth_required, "invalid_session_state"}}
    end
  end

  defp resolve_response(
         tenant,
         account,
         _assignment,
         prospect,
         action,
         attempt,
         %{"outcome" => "succeeded", "storage_state" => storage_state} = body
       ) do
    {:ok, _} =
      ActionAttempts.resolve(tenant, attempt, "succeeded", %{
        external_evidence: body["external_evidence"] || %{}
      })

    Scheduler.consume(tenant.id, attempt.id)

    case LinkedIn.refresh_verified_connection(
           tenant,
           account,
           storage_state,
           body["external_evidence"] || %{}
         ) do
      {:ok, _account} -> :ok
      {:error, _reason} -> LinkedIn.pause_account(tenant, account, "session_persistence_failed")
    end

    emit_action_event(tenant, prospect, action)
    {:ok, :done}
  end

  defp resolve_response(
         tenant,
         account,
         _assignment,
         _prospect,
         _action,
         attempt,
         %{"outcome" => "failed_safe"} = body
       ) do
    {:ok, _} =
      ActionAttempts.resolve(tenant, attempt, "failed_safe", %{
        external_evidence: body["external_evidence"] || %{},
        error_reason: body["error"] || body["session_health"]
      })

    Scheduler.release(tenant.id, attempt.id)

    cond do
      body["reauth_required"] ->
        LinkedIn.pause_account(tenant, account, "session_#{body["session_health"]}")
        {:error, {:reauth_required, body["session_health"]}}

      body["error"] in [
        "proxy_egress_mismatch",
        "proxy_fingerprint_mismatch",
        "proxy_timezone_mismatch"
      ] ->
        LinkedIn.pause_account(tenant, account, body["error"])
        {:error, {:proxy_verification_failed, body["error"]}}

      true ->
        {:error, {:failed_safe, body["error"]}}
    end
  end

  defp resolve_response(
         tenant,
         account,
         _assignment,
         _prospect,
         _action,
         attempt,
         %{"outcome" => "outcome_unknown"} = body
       ) do
    {:ok, _} =
      ActionAttempts.resolve(tenant, attempt, "outcome_unknown", %{
        external_evidence: body["external_evidence"] || %{},
        error_reason: body["error"]
      })

    Scheduler.mark_unknown(tenant.id, attempt.id)

    LinkedIn.pause_account(tenant, account, "action_outcome_unknown")
    {:error, {:outcome_unknown, attempt.id}}
  end

  defp resolve_response(tenant, account, _assignment, _prospect, _action, attempt, _body) do
    {:ok, _attempt} =
      ActionAttempts.resolve(tenant, attempt, "outcome_unknown", %{
        error_reason: "invalid worker response",
        external_evidence: %{"response_shape_valid" => false}
      })

    Scheduler.mark_unknown(tenant.id, attempt.id)

    LinkedIn.pause_account(tenant, account, "invalid_worker_response")
    {:error, {:outcome_unknown, attempt.id}}
  end

  defp active_campaign(%Campaign{status: "active"}), do: :ok
  defp active_campaign(_campaign), do: {:error, :campaign_not_active}

  defp eligible_prospect(%Prospect{} = prospect, "message") do
    if prospect.status not in ["frozen", "discarded"] and Scoring.outreach_eligible?(prospect),
      do: :ok,
      else: {:error, :prospect_not_eligible}
  end

  defp eligible_prospect(%Prospect{} = prospect, _action) do
    if prospect.status not in ["frozen", "discarded", "sql"] and
         (prospect.fit_score || 0) >= (prospect.fit_threshold || 70),
       do: :ok,
       else: {:error, :prospect_not_eligible}
  end

  defp not_suppressed(tenant, prospect_id) do
    if Suppressions.suppressed?(tenant, prospect_id),
      do: {:error, :prospect_suppressed},
      else: :ok
  end

  defp not_suppressed_locked(prospect_id) do
    if Repo.exists?(
         from suppression in Suppression, where: suppression.prospect_id == ^prospect_id
       ),
       do: {:error, :prospect_suppressed},
       else: :ok
  end

  defp expected_versions(account, campaign, prospect, opts) do
    checks = [
      {Keyword.get(opts, :campaign_version), campaign.authorization_version},
      {Keyword.get(opts, :prospect_version), prospect.safety_version},
      {Keyword.get(opts, :connection_version), account.connection_version}
    ]

    if Enum.all?(checks, fn {expected, actual} -> is_nil(expected) or expected == actual end),
      do: :ok,
      else: {:error, :authorization_snapshot_changed}
  end

  defp snapshot_versions(attempt, account, campaign, prospect) do
    if attempt.campaign_version == campaign.authorization_version and
         attempt.prospect_version == prospect.safety_version and
         attempt.connection_version == account.connection_version,
       do: :ok,
       else: {:error, :authorization_snapshot_changed}
  end

  defp authorized_workflow(prospect_id, action, opts) do
    with {:ok, expected_version} <- required_integer(opts, :workflow_lock_version),
         {:ok, expected_owner} <- required_binary(opts, :workflow_owner),
         {:ok, expected_stage} <- required_binary(opts, :workflow_stage),
         {:ok, workflow} <- lock_workflow(prospect_id),
         :ok <-
           compare_workflow(
             workflow,
             expected_version,
             expected_owner,
             expected_stage,
             action,
             Keyword.get(opts, :approval_draft_id),
             Keyword.get(opts, :campaign_id),
             Keyword.get(opts, :linkedin_account_id)
           ) do
      :ok
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp authorized_attempt_workflow(attempt) do
    snapshot = attempt.authorization_snapshot || %{}

    with {:ok, workflow} <- lock_workflow(attempt.prospect_id) do
      compare_workflow(
        workflow,
        attempt.workflow_lock_version,
        snapshot["workflow_owner"],
        snapshot["workflow_stage"],
        attempt.action_type,
        attempt.approval_draft_id,
        attempt.campaign_id,
        attempt.linkedin_account_id
      )
    end
  end

  defp lock_workflow(prospect_id) do
    case Repo.query(
           """
           SELECT lock_version, owner_type, stage, paused, pending_draft_id,
                  campaign_id, linkedin_account_id
           FROM workflow_states
           WHERE prospect_id = $1::uuid
           FOR UPDATE
           """,
           [Ecto.UUID.dump!(prospect_id)]
         ) do
      {:ok,
       %{
         rows: [
           [version, owner, stage, paused, pending_draft_id, campaign_id, linkedin_account_id]
         ]
       }} ->
        {:ok,
         %{
           version: version,
           owner: owner,
           stage: stage,
           paused: paused,
           pending_draft_id: encode_uuid(pending_draft_id),
           campaign_id: encode_uuid(campaign_id),
           linkedin_account_id: encode_uuid(linkedin_account_id)
         }}

      {:ok, %{rows: []}} ->
        {:error, :workflow_authorization_missing}

      {:error, _reason} ->
        {:error, :workflow_authorization_unavailable}
    end
  end

  defp compare_workflow(
         workflow,
         version,
         owner,
         stage,
         action,
         approval_draft_id,
         campaign_id,
         linkedin_account_id
       ) do
    cond do
      workflow.paused ->
        {:error, :workflow_paused}

      workflow.owner != "automation" or owner != "automation" ->
        {:error, :workflow_not_automation_owned}

      workflow.version != version or workflow.stage != stage ->
        {:error, :workflow_authorization_changed}

      not action_allowed_for_stage?(action, workflow.stage) ->
        {:error, :workflow_action_mismatch}

      workflow.campaign_id != campaign_id or
          workflow.linkedin_account_id != linkedin_account_id ->
        {:error, :workflow_binding_changed}

      (action in ["comment", "message"] and approval_draft_id) &&
          workflow.pending_draft_id != approval_draft_id ->
        {:error, :content_approval_changed}

      true ->
        :ok
    end
  end

  defp required_integer(opts, key) do
    case Keyword.get(opts, key) do
      value when is_integer(value) -> {:ok, value}
      _ -> {:error, :workflow_authorization_required}
    end
  end

  defp action_allowed_for_stage?("follow", "follow"), do: true
  defp action_allowed_for_stage?("like", "like"), do: true
  defp action_allowed_for_stage?("comment", "comment"), do: true
  defp action_allowed_for_stage?("connection_request", "connect"), do: true

  defp action_allowed_for_stage?("message", stage)
       when stage in ~w(wait_warmth outreach_send followup_wait),
       do: true

  defp action_allowed_for_stage?(_action, _stage), do: false

  defp required_binary(opts, key) do
    case Keyword.get(opts, key) do
      value when is_binary(value) -> {:ok, value}
      _ -> {:error, :workflow_authorization_required}
    end
  end

  defp encode_uuid(nil), do: nil
  defp encode_uuid(<<_::128>> = binary), do: Ecto.UUID.load!(binary)
  defp encode_uuid(binary) when is_binary(binary), do: binary

  defp approved_message(_campaign, action, _opts) when action not in ["comment", "message"],
    do: :ok

  defp approved_message(_campaign, _action, opts) do
    case {Keyword.get(opts, :approval_draft_id), Keyword.get(opts, :approval_version)} do
      {id, version} when is_binary(id) and is_integer(version) ->
        case Repo.one(from draft in Draft, where: draft.id == ^id, lock: "FOR UPDATE") do
          %Draft{status: "approved", authorization_version: ^version} = draft ->
            Outreach.validate_for_dispatch(%Tenant{id: draft.tenant_id}, draft)

          _ ->
            {:error, :content_approval_invalid}
        end

      _ ->
        {:error, :content_approval_required}
    end
  end

  defp approved_attempt(_campaign, %{action_type: action})
       when action not in ["comment", "message"],
       do: :ok

  defp approved_attempt(_campaign, attempt) do
    case Repo.one(
           from draft in Draft,
             where: draft.id == ^attempt.approval_draft_id,
             lock: "FOR UPDATE"
         ) do
      %Draft{status: "approved", authorization_version: version} = draft
      when version == attempt.approval_version ->
        Outreach.validate_for_dispatch(%Tenant{id: draft.tenant_id}, draft)

      _ ->
        {:error, :content_approval_invalid}
    end
  end

  defp attempt_still_reserved(%{outcome: "reserved"}), do: :ok
  defp attempt_still_reserved(_attempt), do: {:error, :attempt_not_reserved}

  defp attempt_ready_for_mutation(%{outcome: "dispatched", authorized_at: nil}), do: :ok

  defp attempt_ready_for_mutation(%{outcome: "dispatched"}),
    do: {:error, :mutation_authorization_already_consumed}

  defp attempt_ready_for_mutation(_attempt), do: {:error, :attempt_not_dispatched}

  defp account_window_open(account) do
    case Scheduler.execution_window(account) do
      {:open, _deadline} -> :ok
      {:wait, _seconds} -> {:error, :account_business_window_closed}
      {:error, reason} -> {:error, reason}
    end
  end

  defp execute_before(nil), do: :ok

  defp execute_before(deadline) do
    if DateTime.compare(DateTime.utc_now(), deadline) == :lt,
      do: :ok,
      else: {:error, :execution_deadline_expired}
  end

  defp emit_action_event(tenant, prospect, action) do
    case @action_events[action] do
      nil ->
        :ok

      event_type ->
        Events.append(%{
          tenant: tenant,
          prospect_ref: prospect.prospect_ref,
          event_type: event_type,
          payload: %{"direction" => "outbound"},
          fit_score: prospect.fit_score,
          warmth_score: prospect.warmth_score
        })
    end
  end

  defp redact_params(params) do
    params
    |> stringify()
    |> Map.drop(["message_body", "comment_body", "note"])
  end

  defp worker_params(action, params, account, prospect) do
    params
    |> stringify()
    |> Map.put("actor_profile_url", account.profile_url)
    |> then(fn prepared ->
      if action == "comment" do
        Map.put(prepared, "target_owner_profile_url", prospect.linkedin_url)
      else
        prepared
      end
    end)
  end

  defp stringify(map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)

  defp notify_safety(tenant, account, kind, key) do
    Notifications.alert(
      tenant,
      kind,
      %{account_id: account.id, reason: kind},
      "browser-safety:#{account.id}:#{key}"
    )
  end
end
