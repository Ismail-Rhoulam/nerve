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
      Nerve.Scheduler,
      Nerve.LinkedIn,
      Nerve.Campaigns,
      Nerve.Conversations,
      Nerve.LLM
    ],
    exports: [Supervisor, ActionWorker]

  import Ecto.Query

  alias Nerve.{
    BrowserOps,
    Campaigns,
    Conversations,
    LinkedIn,
    LLM,
    Outreach,
    Prospects,
    Repo,
    Scheduler,
    Scoring,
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

    with :ok <- startable(account, prospect),
         {:ok, conversation} <-
           Conversations.get_or_create(tenant, %{
             prospect_id: prospect.id,
             campaign_id: campaign.id,
             linkedin_account_id: account.id
           }),
         {:ok, state} <- ensure_state(tenant, campaign, conversation, prospect),
         {:ok, _pid} <- start_process(tenant, prospect),
         {:ok, _job} <- replace_next(tenant.id, prospect.id, 0) do
      {:ok, state}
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

  def enqueue_next(tenant_id, prospect_id, delay_seconds) do
    tenant_id
    |> next_job_changeset(prospect_id, delay_seconds)
    |> Oban.insert()
  end

  def get_state(%Tenant{} = tenant, prospect_id),
    do: Tenancy.with_tenant(tenant, fn -> Repo.get(State, prospect_id) end)

  def run_step(%Tenant{} = tenant, %Prospect{} = prospect, %State{} = state) do
    if state.owner_type == "human" or state.paused do
      {:cancel, "workflow is not automation-owned"}
    else
      execute_plan(tenant, prospect, state, stage_plan(prospect, state))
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
    Tenancy.with_tenant(tenant, fn ->
      case Repo.get(State, prospect_id) do
        nil ->
          {:error, :workflow_not_found}

        state ->
          {:ok, updated} =
            state
            |> State.changeset(%{
              owner_type: "automation",
              stage: "followup_wait",
              paused: false,
              paused_reason: nil
            })
            |> Repo.update()

          replace_next(tenant.id, prospect_id, 0)
          {:ok, updated}
      end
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
        paused_reason: "awaiting_message_approval",
        pending_draft_id: ^draft_id
      } ->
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
    state
    |> State.changeset(%{
      paused: false,
      paused_reason: nil,
      stage: "outreach_send",
      next_action_at: DateTime.utc_now()
    })
    |> Repo.update()
  end

  defp maybe_mark_approval_resumed(state, :reconcile), do: {:ok, state}

  defp apply_approval_transition(state, transition, tenant, prospect_id, insert_job) do
    with {:ok, _deleted_count} <- delete_pending_jobs(prospect_id),
         {:ok, _job} <- insert_job.(next_job_changeset(tenant.id, prospect_id, 0)),
         {:ok, _state} <- maybe_mark_approval_resumed(state, transition) do
      :ok
    else
      {:error, reason} -> Repo.rollback({:approval_resume_failed, reason})
    end
  end

  defp execute_plan(tenant, prospect, state, {:action, action, next_stage}) do
    account = LinkedIn.get_account!(tenant, state.linkedin_account_id)
    campaign = Campaigns.get_campaign!(tenant, state.campaign_id)

    with {:ok, params, intelligence_id} <-
           dispatch_params(tenant, campaign, prospect, state, action),
         :ok <- Scheduler.reserve(tenant.id, account.id, action),
         {:ok, _result} <-
           BrowserOps.dispatch(tenant, account, campaign, prospect, action, params,
             idempotency_key: idempotency_key(state, action)
           ) do
      after_action(tenant, prospect, state, action, next_stage, intelligence_id)
      :ok
    else
      {:error, {:outcome_unknown, _attempt_id}} ->
        update_state(tenant, state, %{paused: true, paused_reason: "action_outcome_unknown"})
        {:cancel, "action outcome requires reconciliation"}

      {:error, {:reauth_required, _}} ->
        update_state(tenant, state, %{paused: true, paused_reason: "session_reauth_required"})
        {:cancel, "LinkedIn session requires reauthentication"}

      {:error, :account_unavailable} ->
        update_state(tenant, state, %{paused: true, paused_reason: "linkedin_account_unavailable"})

        {:cancel, "LinkedIn account unavailable"}

      {:error, :linkedin_account_unavailable} ->
        update_state(tenant, state, %{paused: true, paused_reason: "linkedin_account_unavailable"})

        {:cancel, "LinkedIn account unavailable"}

      {:error, cap} when cap in [:daily_cap, :weekly_cap] ->
        schedule_state(tenant, state, seconds_to_tomorrow())
        {:cancel, Atom.to_string(cap)}

      {:error, reason} when reason in [:no_relevant_post, :no_commentable_post] ->
        after_action(tenant, prospect, state, action, next_stage, nil)
        :ok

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

  defp execute_plan(tenant, _prospect, state, {:wait, seconds}) do
    schedule_state(tenant, state, seconds)
    :ok
  end

  defp execute_plan(tenant, prospect, state, {:outreach, campaign_id}) do
    campaign = Campaigns.get_campaign!(tenant, campaign_id)

    case build_message(tenant, campaign, prospect) do
      {:ok, body} when campaign.automation_policy == "automatic" ->
        execute_plan(
          tenant,
          prospect,
          state,
          {:action_with_params, :message, "done",
           %{profile_url: prospect.linkedin_url, message_body: body}}
        )

      {:ok, body} ->
        {:ok, draft} =
          Outreach.create_draft(tenant, prospect, "message", body, %{generated_by: "llm"})

        update_state(tenant, state, %{
          paused: true,
          paused_reason: "awaiting_message_approval",
          pending_draft_id: draft.id
        })

        :ok

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp execute_plan(tenant, prospect, state, {:action_with_params, action, next_stage, params}) do
    account = LinkedIn.get_account!(tenant, state.linkedin_account_id)
    campaign = Campaigns.get_campaign!(tenant, state.campaign_id)

    with :ok <- Scheduler.reserve(tenant.id, account.id, action),
         {:ok, _} <-
           BrowserOps.dispatch(tenant, account, campaign, prospect, action, params,
             idempotency_key: idempotency_key(state, action)
           ) do
      after_action(tenant, prospect, state, action, next_stage, nil)
      :ok
    else
      {:error, {:outcome_unknown, _}} ->
        update_state(tenant, state, %{paused: true, paused_reason: "action_outcome_unknown"})
        {:cancel, "message outcome requires reconciliation"}

      {:error, {:reauth_required, _}} ->
        update_state(tenant, state, %{paused: true, paused_reason: "session_reauth_required"})
        {:cancel, "LinkedIn session requires reauthentication"}

      {:error, reason} when reason in [:account_unavailable, :linkedin_account_unavailable] ->
        update_state(tenant, state, %{paused: true, paused_reason: "linkedin_account_unavailable"})

        {:cancel, "LinkedIn account unavailable"}

      {:error, cap} when cap in [:daily_cap, :weekly_cap] ->
        schedule_state(tenant, state, seconds_to_tomorrow())
        {:cancel, Atom.to_string(cap)}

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

  defp execute_plan(tenant, _prospect, state, :done) do
    update_state(tenant, state, %{stage: "done", next_action_at: nil})
    :ok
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

  defp stage_plan(_prospect, %State{stage: "outreach_send"}), do: {:action, :message, "done"}
  defp stage_plan(_prospect, %State{stage: "followup_wait"}), do: :done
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

  defp dispatch_params(tenant, campaign, prospect, _state, :comment) do
    with %Intelligence{} = fact <- latest_post(tenant, prospect),
         content when is_binary(content) <- fact.fact_data["content"],
         {:ok, body} <- LLM.draft_comment(content, campaign_opts(campaign)) do
      {:ok, %{post_url: fact.source_url, comment_body: body}, fact.id}
    else
      _ -> {:error, :no_commentable_post}
    end
  end

  defp dispatch_params(tenant, _campaign, prospect, state, :message) do
    draft = Outreach.get_draft!(tenant, state.pending_draft_id)

    if draft.status == "approved",
      do: {:ok, %{profile_url: prospect.linkedin_url, message_body: draft.body}, nil},
      else: {:error, :message_not_approved}
  end

  defp latest_post(tenant, prospect) do
    tenant
    |> Prospects.list_intelligence(prospect)
    |> Enum.find(&(&1.fact_type == "post" and is_binary(&1.source_url)))
  end

  defp build_message(tenant, campaign, prospect) do
    intelligence =
      tenant
      |> Prospects.list_intelligence(prospect)
      |> Enum.map(
        &%{
          type: &1.fact_type,
          data: &1.fact_data,
          source_type: &1.source_type,
          captured_at: &1.captured_at
        }
      )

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
      cta: campaign.cta
    }

    LLM.draft_message(dossier, campaign_opts(campaign))
  end

  defp campaign_opts(campaign),
    do: [voice: campaign.voice, offer: campaign.offer, cta: campaign.cta]

  defp after_action(tenant, prospect, state, action, next_stage, intelligence_id) do
    if action == :connection_request do
      Prospects.update_lifecycle(tenant, prospect, %{
        connection_sent_at: DateTime.utc_now(),
        status: "engaging"
      })
    end

    attrs = %{
      stage: next_stage,
      action_generation: state.action_generation + 1,
      attempts: 0,
      target_intelligence_id: intelligence_id
    }

    if next_stage in @terminal_stages do
      update_state(tenant, state, Map.put(attrs, :next_action_at, nil))
    else
      seconds = cadence_seconds()

      update_state(
        tenant,
        state,
        Map.put(attrs, :next_action_at, DateTime.add(DateTime.utc_now(), seconds, :second))
      )

      replace_next(tenant.id, prospect.id, seconds)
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

  defp replace_next(tenant_id, prospect_id, delay_seconds) do
    with {:ok, _deleted_count} <- delete_pending_jobs(prospect_id) do
      enqueue_next(tenant_id, prospect_id, delay_seconds)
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

  defp next_job_changeset(tenant_id, prospect_id, delay_seconds) do
    %{prospect_id: prospect_id, tenant_id: tenant_id}
    |> ActionWorker.new(
      scheduled_at: DateTime.add(DateTime.utc_now(), delay_seconds, :second),
      unique: [
        period: :infinity,
        fields: [:worker, :args],
        keys: [:prospect_id],
        states: [:available, :scheduled, :executing, :retryable, :suspended]
      ]
    )
  end

  defp schedule_state(tenant, state, seconds) do
    update_state(tenant, state, %{
      next_action_at: DateTime.add(DateTime.utc_now(), seconds, :second)
    })

    replace_next(tenant.id, state.prospect_id, seconds)
  end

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

  defp cadence_seconds, do: Enum.random(@cadence_min_days..@cadence_max_days) * 86_400
  defp seconds_to_tomorrow, do: 12 * 3600 + Enum.random(0..21_600)
end
