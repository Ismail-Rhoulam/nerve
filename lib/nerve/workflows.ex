defmodule Nerve.Workflows do
  @moduledoc "Durable, campaign-bound prospect workflows for automated warming and outbound."
  use Boundary,
    deps: [
      Nerve,
      Nerve.Repo,
      Nerve.Tenancy,
      Nerve.Prospects,
      Nerve.Scoring,
      Nerve.Outreach,
      Nerve.BrowserOps,
      Nerve.LinkedIn,
      Nerve.Campaigns,
      Nerve.Conversations,
      Nerve.Suppressions,
      Nerve.Events,
      Nerve.LLM
    ],
    exports: [Supervisor, ActionWorker]

  import Ecto.Query

  alias Nerve.{
    BrowserOps,
    Campaigns,
    Conversations,
    Events,
    LinkedIn,
    LLM,
    Outreach,
    Prospects,
    Repo,
    Scoring,
    Suppressions,
    Tenancy
  }

  alias Nerve.Campaigns.Campaign
  alias Nerve.Prospects.{Intelligence, Prospect}
  alias Nerve.Tenancy.Tenant
  alias Nerve.Workflows.{ActionWorker, ProspectServer, State}

  @cadence_min_days 3
  @cadence_max_days 5
  @warmth_recheck_seconds 6 * 3600
  @terminal_stages ~w(done frozen handed_off)

  def start_campaign_prospect(
        %Tenant{} = tenant,
        %Campaign{status: "active"} = campaign,
        %Prospect{} = prospect
      ) do
    account = LinkedIn.get_account!(tenant, campaign.linkedin_account_id)

    with :ok <- not_suppressed(tenant, prospect.id),
         :ok <- startable(account, prospect),
         {:ok, conversation} <-
           Conversations.get_or_create(tenant, %{
             prospect_id: prospect.id,
             campaign_id: campaign.id,
             linkedin_account_id: account.id
           }),
         {:ok, state} <- ensure_state(tenant, campaign, conversation, prospect),
         {:ok, _pid} <- start_process(tenant, prospect) do
      transition_and_schedule(tenant, state, %{}, 0)
    end
  end

  def start_campaign_prospect(_tenant, %Campaign{}, _prospect), do: {:error, :campaign_not_active}

  def start_prospect(_tenant, _prospect), do: {:error, :campaign_required}

  def rehydrate_all do
    for tenant <- Tenancy.list_active(), state <- active_states(tenant) do
      DynamicSupervisor.start_child(
        Nerve.Workflows.DynamicSupervisor,
        {ProspectServer, {tenant.id, state.prospect_id}}
      )
    end

    :ok
  end

  def enqueue_next(tenant_id, prospect_id, campaign_id, delay_seconds) do
    tenant_id
    |> next_job_changeset(prospect_id, campaign_id, delay_seconds)
    |> Oban.insert()
  end

  def get_state(%Tenant{} = tenant, prospect_id),
    do: Tenancy.with_tenant(tenant, fn -> Repo.get(State, prospect_id) end)

  def run_step(%Tenant{} = tenant, %Prospect{} = prospect, %State{} = state, opts \\ []) do
    if state.owner_type == "human" or state.paused do
      {:cancel, "workflow is not automation-owned"}
    else
      execute_plan(tenant, prospect, state, stage_plan(prospect, state), opts)
    end
  end

  @doc """
  Cancels pending automation the instant an inbound reply lands (core invariant:
  a reply stops automation), independent of whether the reply matches a handoff
  signal. Pauses the active automation-owned workflow and deletes its scheduled next
  action. Ownership stays with automation so a matched handoff can still transfer it;
  a human resumes explicitly.

  Uses `update_all` with a `lock_version` bump (not a changeset) so it never raises
  `StaleEntryError` on the concurrent-reply path AND fences any in-flight
  `after_action` optimistic update, preventing a mid-flight step from re-scheduling
  the next job after the reply. No-op for terminal, human-owned, missing, or
  already-paused states except the approval gate, where an inbound reply supersedes
  the pending approval so a later approval cannot wake automation.
  """
  def halt_for_reply(%Tenant{} = tenant, prospect_id) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.update_all(
        from(s in State,
          where:
            s.prospect_id == ^prospect_id and s.owner_type == "automation" and
              s.stage not in ^@terminal_stages and
              (s.paused == false or s.paused_reason == "awaiting_message_approval")
        ),
        set: [
          paused: true,
          paused_reason: "inbound_reply",
          next_action_at: nil,
          updated_at: DateTime.utc_now()
        ],
        inc: [lock_version: 1]
      )

      delete_pending_jobs(prospect_id)
      :ok
    end)
  end

  def stop_for_handoff!(%Tenant{} = _tenant, prospect_id) do
    state = Repo.one(from s in State, where: s.prospect_id == ^prospect_id, lock: "FOR UPDATE")

    if state do
      state
      |> State.changeset(%{
        owner_type: "human",
        stage: "handed_off",
        paused: true,
        paused_reason: "handoff",
        next_action_at: nil
      })
      |> Repo.update!()

      delete_pending_jobs(prospect_id)
    end

    :ok
  end

  def resume_after_handoff(%Tenant{} = tenant, prospect_id) do
    case {Suppressions.suppressed?(tenant, prospect_id), get_state(tenant, prospect_id)} do
      {true, _state} ->
        {:error, :prospect_suppressed}

      {false, nil} ->
        {:error, :workflow_not_found}

      {false, state} ->
        transition_and_schedule(
          tenant,
          state,
          %{
            owner_type: "automation",
            stage: "followup_wait",
            paused: false,
            paused_reason: nil
          },
          0
        )
    end
  end

  def halt_for_suppression(%Tenant{} = tenant, prospect_id) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.update_all(
        from(state in State,
          where: state.prospect_id == ^prospect_id and state.stage not in ^@terminal_stages
        ),
        set: [
          stage: "frozen",
          paused: true,
          paused_reason: "prospect_suppressed",
          next_action_at: nil,
          updated_at: DateTime.utc_now()
        ],
        inc: [lock_version: 1]
      )

      delete_pending_jobs(prospect_id)
      :ok
    end)
  end

  def resolve_handoff!(tenant, prospect_id, "resume") do
    case resume_after_handoff(tenant, prospect_id) do
      {:ok, _state} -> :ok
      {:error, :workflow_not_found} -> :ok
    end
  end

  def resolve_handoff!(_tenant, prospect_id, resolution) when resolution in ~w(freeze complete) do
    case Repo.get(State, prospect_id) do
      nil ->
        :ok

      state ->
        terminal = if resolution == "freeze", do: "frozen", else: "done"

        state
        |> State.changeset(%{
          stage: terminal,
          paused: true,
          paused_reason: "handoff_#{resolution}",
          next_action_at: nil
        })
        |> Repo.update!()

        :ok
    end
  end

  def resume_after_approval(%Tenant{} = tenant, prospect_id, draft, opts \\ []) do
    if draft.status == "approved",
      do: resume_approved_draft(tenant, prospect_id, draft.id, opts),
      else: :ignore
  end

  defp resume_approved_draft(tenant, prospect_id, draft_id, opts) do
    insert_job = Keyword.get(opts, :insert_job, &Oban.insert/1)

    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)

      state =
        Repo.one(from(s in State, where: s.prospect_id == ^prospect_id, lock: "FOR UPDATE"))

      case approval_resume_state(state, draft_id) do
        :not_current ->
          :ignore

        transition when transition in [:resume, :reconcile] ->
          apply_approval_transition(state, transition, tenant, prospect_id, insert_job)
      end
    end)
    |> case do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  defp approval_resume_state(state, draft_id) do
    case state do
      %State{
        paused: true,
        paused_reason: reason,
        pending_draft_id: ^draft_id
      }
      when reason in ["awaiting_message_approval", "awaiting_content_approval"] ->
        :resume

      %State{
        paused: false,
        paused_reason: nil,
        pending_draft_id: ^draft_id,
        stage: "outreach_send"
      } ->
        :reconcile

      _ ->
        :not_current
    end
  end

  defp maybe_mark_approval_resumed(state, :resume) do
    resumed_stage = if state.stage == "comment", do: "comment", else: "outreach_send"

    state
    |> State.changeset(%{
      paused: false,
      paused_reason: nil,
      stage: resumed_stage,
      next_action_at: DateTime.utc_now()
    })
    |> Repo.update()
  end

  defp maybe_mark_approval_resumed(state, :reconcile), do: {:ok, state}

  defp apply_approval_transition(state, transition, tenant, prospect_id, insert_job) do
    with {:ok, _deleted_count} <- delete_pending_jobs(prospect_id),
         {:ok, _job} <-
           insert_job.(next_job_changeset(tenant.id, prospect_id, state.campaign_id, 0)),
         {:ok, _state} <- maybe_mark_approval_resumed(state, transition) do
      :ok
    else
      {:error, reason} -> Repo.rollback({:approval_resume_failed, reason})
    end
  end

  defp execute_plan(tenant, prospect, state, {:action, action, next_stage}, opts) do
    account = LinkedIn.get_account!(tenant, state.linkedin_account_id)
    campaign = Campaigns.get_campaign!(tenant, state.campaign_id)

    with {:ok, params, intelligence_id} <-
           dispatch_params(tenant, campaign, prospect, state, action),
         {:ok, _result} <-
           BrowserOps.dispatch(
             tenant,
             account,
             campaign,
             prospect,
             action,
             params,
             dispatch_authorization_opts(
               tenant,
               account,
               campaign,
               prospect,
               state,
               action,
               opts
             )
           ) do
      after_action(tenant, prospect, state, action, next_stage, intelligence_id, opts)
    else
      {:draft_created, draft, intelligence_id} ->
        prepare_created_draft(
          tenant,
          prospect,
          state,
          campaign,
          draft,
          intelligence_id,
          action,
          next_stage,
          opts
        )

      {:error, {:outcome_unknown, _attempt_id}} ->
        pause_and_cancel(
          tenant,
          state,
          "action_outcome_unknown",
          "action outcome requires reconciliation"
        )

      {:error, {:reauth_required, _}} ->
        pause_and_cancel(
          tenant,
          state,
          "session_reauth_required",
          "LinkedIn session requires reauthentication"
        )

      {:error, {:proxy_verification_failed, reason}} ->
        pause_and_cancel(tenant, state, reason, "LinkedIn proxy verification failed")

      {:error, {:connection_not_verified, reason}} ->
        pause_and_cancel(
          tenant,
          state,
          Atom.to_string(reason),
          "LinkedIn connection not verified"
        )

      {:error, :account_unavailable} ->
        pause_and_cancel(
          tenant,
          state,
          "linkedin_account_unavailable",
          "LinkedIn account unavailable"
        )

      {:error, :linkedin_account_unavailable} ->
        pause_and_cancel(
          tenant,
          state,
          "linkedin_account_unavailable",
          "LinkedIn account unavailable"
        )

      {:error, cap} when cap in [:daily_cap, :weekly_cap] ->
        case schedule_state(tenant, state, seconds_to_tomorrow()) do
          :ok -> {:cancel, Atom.to_string(cap)}
          {:error, reason} -> {:error, reason}
        end

      {:error, reason} when reason in [:no_relevant_post, :no_commentable_post] ->
        after_action(tenant, prospect, state, action, next_stage, nil, opts)

      {:error, {:failed_safe, _reason}} ->
        update_state(tenant, state, %{
          action_generation: state.action_generation + 1,
          attempts: state.attempts + 1
        })

        {:error, :safe_dispatch_failure}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp execute_plan(tenant, _prospect, state, {:wait, seconds}, _opts) do
    schedule_state(tenant, state, seconds)
  end

  defp execute_plan(tenant, prospect, state, {:outreach, campaign_id}, opts) do
    campaign = Campaigns.get_campaign!(tenant, campaign_id)

    case build_message(tenant, campaign, prospect, "initial", 0) do
      {:ok, %{body: body, evidence: evidence}} ->
        with {:ok, draft} <-
               Outreach.create_structured_draft(
                 tenant,
                 prospect,
                 "message",
                 body,
                 evidence,
                 prospect.linkedin_url,
                 %{generated_by: "llm", context_ref: "initial"}
               ) do
          prepare_message_draft(
            tenant,
            prospect,
            state,
            campaign,
            draft,
            "initial",
            "followup_wait",
            opts
          )
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp execute_plan(tenant, prospect, state, {:followup, campaign_id}, opts) do
    campaign = Campaigns.get_campaign!(tenant, campaign_id)

    if state.followup_count >= campaign.max_followups do
      execute_plan(tenant, prospect, state, :done, opts)
    else
      followup_number = state.followup_count + 1

      case build_message(tenant, campaign, prospect, "followup", followup_number) do
        {:ok, %{body: body, evidence: evidence}} ->
          with {:ok, draft} <-
                 Outreach.create_structured_draft(
                   tenant,
                   prospect,
                   "message",
                   body,
                   evidence,
                   prospect.linkedin_url,
                   %{generated_by: "llm", context_ref: "followup:#{followup_number}"}
                 ) do
            prepare_message_draft(
              tenant,
              prospect,
              state,
              campaign,
              draft,
              "followup",
              "followup_wait",
              opts
            )
          end

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp execute_plan(
         tenant,
         prospect,
         state,
         {:action_with_params, action, next_stage, params},
         opts
       ) do
    account = LinkedIn.get_account!(tenant, state.linkedin_account_id)
    campaign = Campaigns.get_campaign!(tenant, state.campaign_id)

    with {:ok, _} <-
           BrowserOps.dispatch(
             tenant,
             account,
             campaign,
             prospect,
             action,
             params,
             dispatch_authorization_opts(
               tenant,
               account,
               campaign,
               prospect,
               state,
               action,
               opts
             )
           ) do
      after_action(tenant, prospect, state, action, next_stage, nil, opts)
    else
      {:error, {:outcome_unknown, _}} ->
        pause_and_cancel(
          tenant,
          state,
          "action_outcome_unknown",
          "message outcome requires reconciliation"
        )

      {:error, {:reauth_required, _}} ->
        pause_and_cancel(
          tenant,
          state,
          "session_reauth_required",
          "LinkedIn session requires reauthentication"
        )

      {:error, {:proxy_verification_failed, reason}} ->
        pause_and_cancel(tenant, state, reason, "LinkedIn proxy verification failed")

      {:error, {:connection_not_verified, reason}} ->
        pause_and_cancel(
          tenant,
          state,
          Atom.to_string(reason),
          "LinkedIn connection not verified"
        )

      {:error, reason} when reason in [:account_unavailable, :linkedin_account_unavailable] ->
        pause_and_cancel(
          tenant,
          state,
          "linkedin_account_unavailable",
          "LinkedIn account unavailable"
        )

      {:error, cap} when cap in [:daily_cap, :weekly_cap] ->
        case schedule_state(tenant, state, seconds_to_tomorrow()) do
          :ok -> {:cancel, Atom.to_string(cap)}
          {:error, reason} -> {:error, reason}
        end

      {:error, {:failed_safe, _reason}} ->
        update_state(tenant, state, %{
          action_generation: state.action_generation + 1,
          attempts: state.attempts + 1
        })

        {:error, :safe_dispatch_failure}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp execute_plan(tenant, _prospect, state, :done, _opts) do
    transition_result(transition_and_schedule(tenant, state, %{stage: "done"}, nil))
  end

  defp stage_plan(_prospect, %State{stage: "follow"}), do: {:action, :follow, "like"}
  defp stage_plan(_prospect, %State{stage: "like"}), do: {:action, :like, "comment"}
  defp stage_plan(_prospect, %State{stage: "comment"}), do: {:action, :comment, "connect"}

  defp stage_plan(_prospect, %State{stage: "connect"}),
    do: {:action, :connection_request, "wait_warmth"}

  defp stage_plan(prospect, %State{stage: "wait_warmth", campaign_id: campaign_id}) do
    if Scoring.outreach_eligible?(prospect),
      do: {:outreach, campaign_id},
      else: {:wait, @warmth_recheck_seconds}
  end

  defp stage_plan(_prospect, %State{stage: "outreach_send"}),
    do: {:action, :message, "followup_wait"}

  defp stage_plan(_prospect, %State{stage: "followup_wait", campaign_id: campaign_id}),
    do: {:followup, campaign_id}

  defp stage_plan(_prospect, _state), do: :done

  defp dispatch_params(_tenant, _campaign, prospect, _state, action)
       when action in [:follow, :connection_request],
       do: {:ok, %{profile_url: prospect.linkedin_url}, nil}

  defp dispatch_params(tenant, _campaign, prospect, _state, :like) do
    case latest_post(tenant, prospect) do
      %Intelligence{} = fact -> {:ok, %{post_url: fact.source_url}, fact.id}
      nil -> {:error, :no_relevant_post}
    end
  end

  defp dispatch_params(tenant, _campaign, _prospect, %{pending_draft_id: draft_id}, :comment)
       when is_binary(draft_id) do
    draft = Outreach.get_draft!(tenant, draft_id)

    with :ok <- Outreach.validate_for_dispatch(tenant, draft) do
      {:ok, %{post_url: draft.target_url, comment_body: draft.body}, draft.target_intelligence_id}
    end
  end

  defp dispatch_params(tenant, campaign, prospect, _state, :comment) do
    with %Intelligence{} = fact <- latest_post(tenant, prospect),
         content when is_binary(content) <- fact.fact_data["content"],
         {:ok, body} <- LLM.draft_comment(content, campaign_opts(campaign)),
         {:ok, draft} <-
           Outreach.create_structured_draft(
             tenant,
             prospect,
             "comment",
             body,
             [fact],
             fact.source_url,
             %{generated_by: "llm", context_ref: fact.source_url}
           ) do
      {:draft_created, draft, fact.id}
    else
      _ -> {:error, :no_commentable_post}
    end
  end

  defp dispatch_params(tenant, _campaign, prospect, state, :message) do
    draft = Outreach.get_draft!(tenant, state.pending_draft_id)

    with :ok <- Outreach.validate_for_dispatch(tenant, draft) do
      {:ok, %{profile_url: prospect.linkedin_url, message_body: draft.body}, nil}
    end
  end

  defp latest_post(tenant, prospect) do
    tenant
    |> Prospects.list_intelligence(prospect)
    |> Enum.find(&(&1.fact_type == "post" and is_binary(&1.source_url)))
  end

  defp build_message(tenant, campaign, prospect, message_kind, followup_number) do
    intelligence =
      tenant
      |> Prospects.list_intelligence(prospect)
      |> Enum.map(fn item ->
        %{
          id: item.id,
          type: item.fact_type,
          data: item.fact_data,
          source_type: item.source_type,
          source_url: item.source_url,
          captured_at: item.captured_at,
          fresh_until: item.fresh_until
        }
      end)

    dossier = %{
      first_name: prospect.full_name && List.first(String.split(prospect.full_name, " ")),
      company: prospect.company_name,
      title: prospect.title,
      fit_score: prospect.fit_score,
      fit_icp_version: prospect.fit_icp_version,
      warmth_score: prospect.warmth_score,
      intelligence: intelligence,
      offer: campaign.offer,
      voice: campaign.voice,
      cta: campaign.cta,
      message_kind: message_kind,
      followup_number: followup_number
    }

    with {:ok, body} <- LLM.draft_message(dossier, campaign_opts(campaign)) do
      evidence = Prospects.list_intelligence(tenant, prospect)
      {:ok, %{body: body, evidence: evidence}}
    end
  end

  defp campaign_opts(campaign),
    do: [voice: campaign.voice, offer: campaign.offer, cta: campaign.cta]

  defp after_action(tenant, prospect, state, action, next_stage, intelligence_id, opts) do
    if action == :connection_request do
      Prospects.update_lifecycle(tenant, prospect, %{
        connection_sent_at: DateTime.utc_now(),
        status: "engaging"
      })
    end

    {next_stage, followup_count, delay_seconds} =
      message_transition(tenant, state, action, next_stage)

    attrs = %{
      stage: next_stage,
      action_generation: state.action_generation + 1,
      attempts: 0,
      target_intelligence_id: intelligence_id,
      followup_count: followup_count,
      followup_scheduled_at:
        if(action == :message and next_stage == "followup_wait",
          do: DateTime.add(DateTime.utc_now(), delay_seconds, :second),
          else: state.followup_scheduled_at
        ),
      pending_draft_id: if(action in [:comment, :message], do: nil, else: state.pending_draft_id),
      pending_kind: if(action in [:comment, :message], do: nil, else: state.pending_kind)
    }

    local_effects = fn ->
      with :ok <- normalize_local_effect(maybe_mark_draft_dispatched(tenant, state, action)),
           :ok <-
             normalize_local_effect(
               maybe_emit_followup(tenant, prospect, state, action, followup_count)
             ) do
        run_local_transition_hook(opts, :before_workflow_update)
      end
    end

    result =
      if next_stage in @terminal_stages do
        transition_and_schedule(tenant, state, attrs, nil, before_update: local_effects)
      else
        transition_and_schedule(tenant, state, attrs, delay_seconds, before_update: local_effects)
      end

    transition_result(result)
  end

  defp message_transition(tenant, state, :message, _next_stage) do
    campaign = Campaigns.get_campaign!(tenant, state.campaign_id)
    is_followup = state.pending_kind == "followup"
    count = state.followup_count + if(is_followup, do: 1, else: 0)
    stage = if count >= campaign.max_followups, do: "done", else: "followup_wait"

    delay_days =
      state.followup_delay_days || randomized_followup_days(campaign.followup_interval_days)

    {stage, count, delay_days * 86_400}
  end

  defp message_transition(_tenant, state, _action, next_stage),
    do: {next_stage, state.followup_count, cadence_seconds()}

  defp maybe_mark_draft_dispatched(_tenant, %{pending_draft_id: nil}, action)
       when action in [:comment, :message],
       do: :ok

  defp maybe_mark_draft_dispatched(tenant, state, action) when action in [:comment, :message] do
    state.pending_draft_id
    |> then(&Outreach.get_draft!(tenant, &1))
    |> then(&Outreach.mark_dispatched(tenant, &1))
  end

  defp maybe_mark_draft_dispatched(_tenant, _state, _action), do: :ok

  defp maybe_emit_followup(tenant, prospect, %{pending_kind: "followup"}, :message, count) do
    Events.append(%{
      tenant: tenant,
      prospect_ref: prospect.prospect_ref,
      event_type: "followup_sent",
      payload: %{"followup_number" => Integer.to_string(count)},
      fit_score: prospect.fit_score,
      warmth_score: prospect.warmth_score
    })
  end

  defp maybe_emit_followup(_tenant, _prospect, _state, _action, _count), do: :ok

  defp normalize_local_effect(:ok), do: :ok
  defp normalize_local_effect({:ok, _record}), do: :ok
  defp normalize_local_effect({:error, reason}), do: {:error, reason}

  defp run_local_transition_hook(opts, boundary) do
    case Keyword.get(opts, :local_transition_hook) do
      hook when is_function(hook, 1) -> hook.(boundary)
      _ -> :ok
    end
  end

  defp prepare_created_draft(
         tenant,
         prospect,
         state,
         campaign,
         draft,
         intelligence_id,
         action,
         next_stage,
         opts
       ) do
    attrs = %{pending_draft_id: draft.id, target_intelligence_id: intelligence_id}

    if campaign.automation_policy == "review_required" do
      pause_state(tenant, state, Map.put(attrs, :paused_reason, "awaiting_content_approval"))
    else
      with {:ok, approved} <- Outreach.authorize_automatic(tenant, draft) do
        updated = update_state(tenant, state, attrs)

        execute_plan(
          tenant,
          prospect,
          updated,
          {:action, action, next_stage},
          Keyword.put(opts, :approval_version, approved.authorization_version)
        )
      end
    end
  end

  defp prepare_message_draft(
         tenant,
         prospect,
         state,
         campaign,
         draft,
         pending_kind,
         next_stage,
         opts
       ) do
    attrs = %{
      pending_draft_id: draft.id,
      pending_kind: pending_kind,
      followup_delay_days:
        state.followup_delay_days || randomized_followup_days(campaign.followup_interval_days)
    }

    if campaign.automation_policy == "review_required" do
      pause_state(tenant, state, Map.put(attrs, :paused_reason, "awaiting_message_approval"))
    else
      with {:ok, approved} <- Outreach.authorize_automatic(tenant, draft) do
        updated = update_state(tenant, state, attrs)

        execute_plan(
          tenant,
          prospect,
          updated,
          {:action_with_params, :message, next_stage,
           %{profile_url: prospect.linkedin_url, message_body: approved.body}},
          Keyword.put(opts, :approval_version, approved.authorization_version)
        )
      end
    end
  end

  defp ensure_state(tenant, campaign, conversation, prospect) do
    Tenancy.with_tenant(tenant, fn ->
      attrs = %{
        prospect_id: prospect.id,
        tenant_id: tenant.id,
        linkedin_account_id: campaign.linkedin_account_id,
        campaign_id: campaign.id,
        conversation_id: conversation.id,
        stage: "follow",
        owner_type: "automation"
      }

      case Repo.get(State, prospect.id) do
        nil -> %State{} |> State.changeset(attrs) |> Repo.insert()
        state -> {:ok, state}
      end
    end)
  end

  defp start_process(tenant, prospect) do
    case DynamicSupervisor.start_child(
           Nerve.Workflows.DynamicSupervisor,
           {ProspectServer, {tenant.id, prospect.id}}
         ) do
      {:error, {:already_started, pid}} -> {:ok, pid}
      result -> result
    end
  end

  defp delete_pending_jobs(prospect_id) do
    query =
      Oban.Job.query(
        worker: ActionWorker,
        args: %{prospect_id: prospect_id},
        state: ~w(scheduled available retryable suspended)
      )

    Oban.delete_all_jobs(query)
  end

  defp next_job_changeset(tenant_id, prospect_id, campaign_id, delay_seconds) do
    %{prospect_id: prospect_id, tenant_id: tenant_id, campaign_id: campaign_id}
    |> ActionWorker.new(
      scheduled_at: DateTime.add(DateTime.utc_now(), delay_seconds, :second),
      unique: [
        period: :infinity,
        fields: [:worker, :args],
        keys: [:prospect_id],
        states: [:available, :scheduled, :retryable, :suspended]
      ]
    )
  end

  defp schedule_state(tenant, state, seconds) do
    transition_result(transition_and_schedule(tenant, state, %{}, seconds))
  end

  @doc false
  def transition_and_schedule(tenant, state, attrs, delay_seconds, opts \\ []) do
    insert_job = Keyword.get(opts, :insert_job, &Oban.insert/1)
    before_update = Keyword.get(opts, :before_update, fn -> :ok end)

    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)

      current =
        Repo.one(from(s in State, where: s.prospect_id == ^state.prospect_id, lock: "FOR UPDATE"))

      cond do
        is_nil(current) ->
          Repo.rollback(:workflow_not_found)

        current.lock_version != state.lock_version ->
          Repo.rollback(:stale_workflow_state)

        true ->
          apply_scheduled_transition(
            current,
            attrs,
            delay_seconds,
            tenant.id,
            insert_job,
            before_update
          )
      end
    end)
    |> case do
      {:ok, updated} -> {:ok, updated}
      {:error, reason} -> {:error, reason}
    end
  end

  defp apply_scheduled_transition(
         current,
         attrs,
         delay_seconds,
         tenant_id,
         insert_job,
         before_update
       ) do
    next_action_at =
      if is_integer(delay_seconds),
        do: DateTime.add(DateTime.utc_now(), delay_seconds, :second),
        else: nil

    with {:ok, _deleted_count} <- delete_pending_jobs(current.prospect_id),
         {:ok, _job} <-
           maybe_insert_next_job(insert_job, tenant_id, current.prospect_id, delay_seconds),
         :ok <- before_update.(),
         {:ok, updated} <-
           current
           |> State.changeset(Map.put(attrs, :next_action_at, next_action_at))
           |> Repo.update() do
      updated
    else
      {:error, reason} -> Repo.rollback({:workflow_transition_failed, reason})
    end
  end

  defp maybe_insert_next_job(_insert_job, _tenant_id, _prospect_id, nil), do: {:ok, nil}

  defp maybe_insert_next_job(insert_job, tenant_id, prospect_id, delay_seconds) do
    state = Repo.get!(State, prospect_id)
    insert_job.(next_job_changeset(tenant_id, prospect_id, state.campaign_id, delay_seconds))
  end

  defp pause_state(tenant, state, attrs) do
    attrs = Map.merge(attrs, %{paused: true})
    transition_result(transition_and_schedule(tenant, state, attrs, nil))
  end

  defp pause_and_cancel(tenant, state, reason, message) do
    case pause_state(tenant, state, %{paused_reason: reason}) do
      :ok -> {:cancel, message}
      {:error, transition_reason} -> {:error, transition_reason}
    end
  end

  defp transition_result({:ok, _state}), do: :ok
  defp transition_result({:error, reason}), do: {:error, reason}

  defp update_state(tenant, state, attrs) do
    Tenancy.with_tenant(tenant, fn -> state |> State.changeset(attrs) |> Repo.update!() end)
  end

  defp active_states(tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(from state in State, where: state.stage not in ^@terminal_stages)
    end)
  end

  defp idempotency_key(state, action) do
    :crypto.hash(
      :sha256,
      Enum.join(
        [
          state.linkedin_account_id,
          state.prospect_id,
          state.stage,
          state.action_generation,
          action
        ],
        ":"
      )
    )
    |> Base.url_encode64(padding: false)
  end

  defp dispatch_authorization_opts(
         tenant,
         account,
         campaign,
         prospect,
         state,
         action,
         opts
       ) do
    base = [
      idempotency_key: idempotency_key(state, action),
      workflow_lock_version: state.lock_version,
      workflow_owner: state.owner_type,
      workflow_stage: state.stage,
      campaign_id: campaign.id,
      linkedin_account_id: account.id,
      campaign_version: campaign.authorization_version,
      prospect_version: prospect.safety_version,
      connection_version: account.connection_version,
      execute_before: Keyword.get(opts, :execute_before)
    ]

    if action in [:comment, :message] and is_binary(state.pending_draft_id) do
      draft = Outreach.get_draft!(tenant, state.pending_draft_id)

      Keyword.merge(base,
        approval_draft_id: draft.id,
        approval_version: draft.authorization_version
      )
    else
      base
    end
  end

  defp startable(account, prospect) do
    cond do
      account.status != "active" or account.health_status != "healthy" ->
        {:error, :linkedin_account_unavailable}

      (prospect.fit_score || 0) < (prospect.fit_threshold || 70) ->
        {:error, :fit_not_qualified}

      true ->
        :ok
    end
  end

  defp not_suppressed(tenant, prospect_id) do
    if Suppressions.suppressed?(tenant, prospect_id),
      do: {:error, :prospect_suppressed},
      else: :ok
  end

  defp cadence_seconds, do: Enum.random(@cadence_min_days..@cadence_max_days) * 86_400
  defp randomized_followup_days(configured), do: Enum.random(max(3, configured)..5)
  defp seconds_to_tomorrow, do: 12 * 3600 + Enum.random(0..21_600)
end
