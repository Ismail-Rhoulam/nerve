defmodule Nerve.Workflows do
  @moduledoc """
  The OTP prospect-workflow engine (.docs/02, .docs/04 §3). One supervised process
  per active prospect drives the engagement sequence:

      follow → like → connect → wait_warmth → outreach(draft, PAUSE) → send → done

  Durable waits live in Oban (the alarm clock), not Process timers; the stage lives
  in `workflow_states` so a crash/deploy rehydrates exactly. Every action passes the
  central window + cap gates (Scheduler) before BrowserOps. The sequence is strict —
  a cold profile is never skipped ahead regardless of Fit. Comments stay human-
  initiated (a human picks the post); messages pause for human approval.
  """
  use Boundary,
    deps: [
      Nerve,
      Nerve.Repo,
      Nerve.Tenancy,
      Nerve.Prospects,
      Nerve.Scoring,
      Nerve.Outreach,
      Nerve.Events,
      Nerve.BrowserOps,
      Nerve.Scheduler,
      Nerve.Pilot
    ],
    exports: [Supervisor, ActionWorker]

  import Ecto.Query

  alias Nerve.{Repo, Tenancy, Prospects, Scoring, Outreach, Events, BrowserOps, Scheduler, Pilot}
  alias Nerve.Tenancy.Tenant
  alias Nerve.Prospects.Prospect
  alias Nerve.Workflows.{State, ProspectServer, ActionWorker}

  @cadence_min_days 3
  @cadence_max_days 5
  @warmth_recheck_seconds 6 * 3600
  @terminal_stages ~w(done sql frozen)
  @replaceable_job_states ~w(scheduled available retryable suspended)
  @pending_job_states ~w(scheduled available retryable suspended)

  # --- Lifecycle -------------------------------------------------------------

  @doc "Starts (or re-attaches) the supervised workflow process for a prospect."
  @spec start_prospect(Tenant.t(), Prospect.t()) :: {:ok, pid()} | {:error, term()}
  def start_prospect(%Tenant{} = tenant, %Prospect{} = prospect) do
    {:ok, _state} = ensure_state(tenant, prospect)

    case DynamicSupervisor.start_child(
           Nerve.Workflows.DynamicSupervisor,
           {ProspectServer, {tenant.id, prospect.id}}
         ) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      other -> other
    end
  end

  @doc """
  Starts a prospect workflow from the prioritized queue.

  This is the operator-safe entrypoint: it refuses low-Fit or terminal prospects,
  creates the durable state, starts the supervised process, and schedules the
  first workflow tick. Later stages still enforce windows, quotas, and the human
  approval gate before any outreach message is sent.
  """
  @spec start_from_queue(Tenant.t(), Prospect.t()) ::
          {:ok, State.t()}
          | {:error,
             :not_startable
             | :workflow_paused
             | :workflow_terminal
             | :daily_cap
             | :weekly_cap
             | term()}
  def start_from_queue(%Tenant{} = tenant, %Prospect{} = prospect) do
    case Prospects.priority_entry(prospect) do
      %{category: category} when category in [:low_fit, :paused_or_done] ->
        {:error, :not_startable}

      _entry ->
        do_start_from_queue(tenant, prospect)
    end
  end

  @doc "Summarizes a prospect workflow for operator UI surfaces."
  @spec workflow_summary(Tenant.t(), Ecto.UUID.t()) :: map()
  def workflow_summary(%Tenant{} = tenant, prospect_id) do
    case get_state(tenant, prospect_id) do
      nil ->
        %{
          status: :not_started,
          label: "Not started",
          stage: nil,
          next_action_at: nil,
          next_action_label: "Not scheduled",
          can_start: true,
          can_pause: false,
          can_resume: false,
          can_freeze: false
        }

      %State{stage: stage} = state when stage in @terminal_stages ->
        %{
          status: :done,
          label: terminal_label(stage),
          stage: stage,
          next_action_at: state.next_action_at,
          next_action_label: next_action_label(state.next_action_at),
          can_start: false,
          can_pause: false,
          can_resume: false,
          can_freeze: false
        }

      %State{paused: true, paused_reason: reason, stage: stage} = state ->
        %{
          status: :paused,
          label: "Paused: #{reason || stage}",
          stage: stage,
          next_action_at: state.next_action_at,
          next_action_label: next_action_label(state.next_action_at),
          can_start: false,
          can_pause: false,
          can_resume: resumable_pause?(state),
          can_freeze: true
        }

      %State{stage: stage} = state ->
        %{
          status: :running,
          label: "Running: #{stage_label(stage)}",
          stage: stage,
          next_action_at: state.next_action_at,
          next_action_label: next_action_label(state.next_action_at),
          can_start: false,
          can_pause: true,
          can_resume: false,
          can_freeze: true
        }
    end
  end

  @doc "Pauses an active workflow from the operator queue."
  @spec pause_from_queue(Tenant.t(), Prospect.t()) ::
          {:ok, State.t()}
          | {:error, :workflow_not_started | :workflow_terminal | :approval_required | term()}
  def pause_from_queue(%Tenant{} = tenant, %Prospect{} = prospect) do
    case get_state(tenant, prospect.id) do
      nil ->
        {:error, :workflow_not_started}

      %State{stage: stage} when stage in @terminal_stages ->
        {:error, :workflow_terminal}

      %State{paused: true, paused_reason: "awaiting_message_approval"} ->
        {:error, :approval_required}

      %State{paused: true} = state ->
        {:ok, state}

      %State{} = state ->
        workflow_transaction(tenant, fn ->
          updated = update_state!(state, %{paused: true, paused_reason: "operator_pause"})

          append_workflow_event!(tenant, prospect, updated, "workflow_paused", %{
            "source" => "operator_queue",
            "workflow_status" => "paused",
            "pause_reason" => "operator_pause"
          })

          updated
        end)
    end
  end

  @doc "Resumes an operator-paused workflow without bypassing message approval."
  @spec resume_from_queue(Tenant.t(), Prospect.t()) ::
          {:ok, State.t()}
          | {:error,
             :workflow_not_started
             | :workflow_terminal
             | :workflow_not_paused
             | :approval_required
             | term()}
  def resume_from_queue(%Tenant{} = tenant, %Prospect{} = prospect) do
    case get_state(tenant, prospect.id) do
      nil ->
        {:error, :workflow_not_started}

      %State{stage: stage} when stage in @terminal_stages ->
        {:error, :workflow_terminal}

      %State{paused: false} ->
        {:error, :workflow_not_paused}

      %State{paused: true, paused_reason: "awaiting_message_approval"} ->
        {:error, :approval_required}

      %State{} = state ->
        pause_reason = state.paused_reason || "operator_pause"

        with :ok <- workflow_action_allowed?(tenant, state) do
          workflow_transaction(tenant, fn ->
            updated =
              update_state!(state, %{
                paused: false,
                paused_reason: nil,
                next_action_at: DateTime.utc_now()
              })

            append_workflow_event!(tenant, prospect, updated, "workflow_resumed", %{
              "source" => "operator_queue",
              "workflow_status" => "running",
              "pause_reason" => pause_reason
            })

            replace_next!(tenant.id, prospect.id, 0)
            updated
          end)
        end
    end
  end

  @doc "Freezes a workflow and the prospect lifecycle from the operator queue."
  @spec freeze_from_queue(Tenant.t(), Prospect.t()) ::
          {:ok, State.t()} | {:error, :workflow_not_started | :workflow_terminal | term()}
  def freeze_from_queue(%Tenant{} = tenant, %Prospect{} = prospect) do
    case get_state(tenant, prospect.id) do
      nil ->
        {:error, :workflow_not_started}

      %State{stage: stage} when stage in @terminal_stages ->
        {:error, :workflow_terminal}

      %State{} = state ->
        workflow_transaction(tenant, fn ->
          update_prospect_lifecycle!(prospect, %{status: "frozen"})

          updated =
            update_state!(state, %{
              stage: "frozen",
              paused: true,
              paused_reason: "operator_freeze",
              next_action_at: nil
            })

          append_workflow_event!(tenant, prospect, updated, "workflow_frozen", %{
            "source" => "operator_queue",
            "workflow_status" => "frozen",
            "pause_reason" => "operator_freeze"
          })

          updated
        end)
    end
  end

  @doc "Boot-time re-spawn: restart a process per active, non-terminal workflow (.docs/02)."
  def rehydrate_all do
    for tenant <- Tenancy.list_active(),
        state <- active_states(tenant) do
      DynamicSupervisor.start_child(
        Nerve.Workflows.DynamicSupervisor,
        {ProspectServer, {tenant.id, state.prospect_id}}
      )
    end

    :ok
  end

  @doc "Enqueues the next durable action tick for a prospect (jittered, never a Process timer)."
  def enqueue_next(tenant_id, prospect_id, delay_seconds) do
    base = DateTime.add(DateTime.utc_now(), delay_seconds, :second)

    %{prospect_id: prospect_id, tenant_id: tenant_id}
    |> ActionWorker.new(scheduled_at: base)
    |> Oban.insert()
  end

  # --- State persistence (RLS-scoped) ---------------------------------------

  @spec ensure_state(Tenant.t(), Prospect.t()) :: {:ok, State.t()}
  def ensure_state(%Tenant{} = tenant, %Prospect{} = prospect) do
    Tenancy.with_tenant(tenant, fn ->
      case Repo.get(State, prospect.id) do
        nil ->
          {:ok, state} =
            %State{}
            |> State.changeset(%{prospect_id: prospect.id, tenant_id: tenant.id, stage: "follow"})
            |> Repo.insert()

          {:ok, state}

        state ->
          {:ok, state}
      end
    end)
  end

  defp do_start_from_queue(%Tenant{} = tenant, %Prospect{} = prospect) do
    case get_state(tenant, prospect.id) do
      nil ->
        with :ok <- Scheduler.action_allowed?(tenant.id, :follow),
             {:ok, _pid} <- start_prospect(tenant, prospect),
             %State{} = state <- get_state(tenant, prospect.id) do
          workflow_transaction(tenant, fn ->
            updated = update_state!(state, %{next_action_at: DateTime.utc_now()})

            append_workflow_event!(tenant, prospect, updated, "workflow_started", %{
              "source" => "operator_queue",
              "workflow_status" => "running"
            })

            replace_next!(tenant.id, prospect.id, 0)
            updated
          end)
        end

      %State{paused: true} ->
        {:error, :workflow_paused}

      %State{stage: stage} when stage in @terminal_stages ->
        {:error, :workflow_terminal}

      %State{} = state ->
        {:ok, state}
    end
  end

  defp terminal_label("done"), do: "Done"
  defp terminal_label("sql"), do: "SQL handoff"
  defp terminal_label("frozen"), do: "Frozen"

  defp resumable_pause?(%State{paused_reason: "awaiting_message_approval"}), do: false
  defp resumable_pause?(%State{stage: stage}) when stage in @terminal_stages, do: false
  defp resumable_pause?(%State{}), do: true

  defp next_action_label(nil), do: "Not scheduled"

  defp next_action_label(%DateTime{} = at) do
    Calendar.strftime(at, "%b %d %H:%M UTC")
  end

  defp append_workflow_event(
         %Tenant{} = tenant,
         %Prospect{} = prospect,
         %State{} = state,
         event_type,
         payload
       ) do
    Events.append(%{
      tenant: tenant,
      prospect_ref: prospect.prospect_ref,
      event_type: event_type,
      payload: Map.put(payload, "stage", state.stage),
      fit_score: prospect.fit_score,
      warmth_score: prospect.warmth_score
    })
  end

  defp stage_label(stage) do
    stage
    |> String.replace("_", " ")
    |> String.capitalize()
  end

  def get_state(%Tenant{} = tenant, prospect_id) do
    Tenancy.with_tenant(tenant, fn -> Repo.get(State, prospect_id) end)
  end

  defp active_states(%Tenant{} = tenant) do
    import Ecto.Query

    Tenancy.with_tenant(tenant, fn ->
      Repo.all(from s in State, where: s.stage not in ["done", "frozen", "sql"])
    end)
  end

  defp update_state(%Tenant{} = tenant, %State{} = state, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      {:ok, s} = state |> State.changeset(attrs) |> Repo.update()
      s
    end)
  end

  defp workflow_transaction(%Tenant{} = tenant, fun) do
    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)
      fun.()
    end)
  end

  defp update_state!(%State{} = state, attrs) do
    case state |> State.changeset(attrs) |> Repo.update() do
      {:ok, updated} -> updated
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp update_prospect_lifecycle!(%Prospect{} = prospect, attrs) do
    case prospect |> Prospect.lifecycle_changeset(attrs) |> Repo.update() do
      {:ok, updated} -> updated
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp append_workflow_event!(tenant, prospect, state, event_type, payload) do
    case append_workflow_event(tenant, prospect, state, event_type, payload) do
      {:ok, event} -> event
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp workflow_action_allowed?(%Tenant{} = tenant, %State{} = state) do
    case quota_action_for_stage(state.stage) do
      nil -> :ok
      action -> Scheduler.action_allowed?(tenant.id, action)
    end
  end

  defp quota_action_for_stage("follow"), do: :follow
  defp quota_action_for_stage("like"), do: :like
  defp quota_action_for_stage("connect"), do: :connection_request
  defp quota_action_for_stage("outreach_send"), do: :message
  defp quota_action_for_stage(_stage), do: nil

  defp replace_next!(tenant_id, prospect_id, delay_seconds) do
    delete_pending_workflow_jobs!(prospect_id)
    enqueue_next!(tenant_id, prospect_id, delay_seconds)
  end

  defp delete_pending_workflow_jobs!(prospect_id) do
    query =
      Oban.Job.query(
        worker: ActionWorker,
        args: %{prospect_id: prospect_id},
        state: @replaceable_job_states
      )

    try do
      {:ok, _count} = Oban.delete_all_jobs(query)
      :ok
    rescue
      exception -> Repo.rollback(exception)
    end
  end

  defp enqueue_next!(tenant_id, prospect_id, delay_seconds) do
    case enqueue_next(tenant_id, prospect_id, delay_seconds) do
      {:ok, %{conflict?: false} = job} -> job
      {:ok, %{conflict?: true}} -> Repo.rollback(:workflow_job_conflict)
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp schedule_next!(tenant_id, prospect_id, delay_seconds) do
    case schedule_next(tenant_id, prospect_id, delay_seconds) do
      :ok -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp schedule_next(tenant_id, prospect_id, delay_seconds) do
    case enqueue_next(tenant_id, prospect_id, delay_seconds) do
      {:ok, %{conflict?: false}} ->
        :ok

      {:ok, %{conflict?: true}} ->
        if pending_workflow_job_exists?(prospect_id),
          do: :ok,
          else: {:error, :workflow_job_conflict}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp pending_workflow_job_exists?(prospect_id) do
    query =
      Oban.Job.query(
        worker: ActionWorker,
        args: %{prospect_id: prospect_id},
        state: @pending_job_states
      )

    Repo.exists?(query)
  end

  defp tx_result({:ok, result}), do: result
  defp tx_result({:error, reason}), do: {:error, reason}

  # --- The driver (called by the ActionWorker at execution time) ------------

  @doc """
  Runs the current stage for a prospect. The caller (ActionWorker) has already
  confirmed the prospect is in-window and not paused. Returns `:ok` (handled,
  possibly rescheduled), `{:cancel, reason}` (drop this tick), or `{:error, _}`
  (let Oban retry with backoff).
  """
  @spec run_step(Tenant.t(), Prospect.t(), State.t()) ::
          :ok | {:cancel, String.t()} | {:error, term()}
  def run_step(_tenant, _prospect, %State{paused: true}) do
    {:cancel, "workflow paused"}
  end

  def run_step(%Tenant{} = tenant, %Prospect{} = prospect, %State{} = state) do
    case stage_plan(prospect, state) do
      {:action, action, next_stage} ->
        do_action(tenant, prospect, state, action, next_stage)

      {:wait, seconds} ->
        workflow_transaction(tenant, fn ->
          update_state!(state, %{
            next_action_at: DateTime.add(DateTime.utc_now(), seconds, :second)
          })

          schedule_next!(tenant.id, prospect.id, seconds)
          :ok
        end)
        |> tx_result()

      {:draft_and_pause, :message} ->
        with {:ok, draft} <- Pilot.draft_message(tenant, prospect) do
          updated =
            update_state(tenant, state, %{
              paused: true,
              paused_reason: "awaiting_message_approval",
              pending_draft_id: draft.id
            })

          with {:ok, _event} <-
                 append_workflow_event(tenant, prospect, updated, "workflow_paused", %{
                   "source" => "workflow_engine",
                   "workflow_status" => "paused",
                   "pause_reason" => "awaiting_message_approval"
                 }) do
            :ok
          end
        end

      :done ->
        update_state(tenant, state, %{stage: "done"})
        :ok
    end
  end

  @doc """
  Resumes a paused workflow when its pending draft is approved. Only an approved
  message draft matching the pending id advances the workflow (the human gate).
  """
  def resume_after_approval(%Tenant{} = tenant, prospect_id, draft) do
    state = get_state(tenant, prospect_id)

    if state && state.paused && state.pending_draft_id == draft.id && draft.status == "approved" do
      prospect = Prospects.get!(tenant, prospect_id)

      case workflow_transaction(tenant, fn ->
             updated =
               update_state!(state, %{
                 paused: false,
                 paused_reason: nil,
                 stage: "outreach_send",
                 next_action_at: DateTime.utc_now()
               })

             append_workflow_event!(tenant, prospect, updated, "workflow_resumed", %{
               "source" => "approval_queue",
               "workflow_status" => "running",
               "pause_reason" => "awaiting_message_approval"
             })

             replace_next!(tenant.id, prospect_id, 0)
             :ok
           end) do
        {:ok, :ok} -> :ok
        {:error, _reason} -> :ignore
      end
    else
      :ignore
    end
  end

  # --- Stage machine ---------------------------------------------------------

  # Strict sequence — never skip ahead on a cold profile (.docs/04 §3).
  defp stage_plan(_prospect, %State{stage: "follow"}), do: {:action, :follow, "like"}
  defp stage_plan(_prospect, %State{stage: "like"}), do: {:action, :like, "connect"}

  defp stage_plan(_prospect, %State{stage: "connect"}),
    do: {:action, :connection_request, "wait_warmth"}

  defp stage_plan(prospect, %State{stage: "wait_warmth"}) do
    if Scoring.outreach_eligible?(prospect),
      do: {:action, :__advance__, "outreach"},
      else: {:wait, @warmth_recheck_seconds}
  end

  defp stage_plan(_prospect, %State{stage: "outreach"}), do: {:draft_and_pause, :message}
  defp stage_plan(_prospect, %State{stage: "outreach_send"}), do: {:action, :message, "done"}
  defp stage_plan(_prospect, %State{stage: _terminal}), do: :done

  # A pure stage advance with no browser action (wait_warmth → outreach).
  defp do_action(tenant, _prospect, state, :__advance__, next_stage) do
    workflow_transaction(tenant, fn ->
      update_state!(state, %{stage: next_stage, next_action_at: DateTime.utc_now()})
      schedule_next!(tenant.id, state.prospect_id, 0)
      :ok
    end)
    |> tx_result()
  end

  defp do_action(tenant, prospect, state, action, next_stage) do
    with {:ok, params} <- dispatch_params(tenant, prospect, state, action),
         :ok <- Scheduler.reserve(tenant.id, action) do
      case BrowserOps.dispatch(tenant, prospect, action, params) do
        {:ok, :done} ->
          after_action(tenant, prospect, state, action, next_stage)

        {:error, {:reauth_required, _health}} ->
          update_state(tenant, state, %{paused: true, paused_reason: "session_reauth_required"})
          {:cancel, "session needs re-auth — paused for ops"}

        {:error, {:outcome_unknown, _reason}} ->
          update_state(tenant, state, %{
            paused: true,
            paused_reason: "action_outcome_unknown"
          })

          {:cancel, "action outcome unknown - paused for reconciliation"}

        {:error, {:failed_safe, _reason}} ->
          {:error, :dispatch_failed_safe}

        {:error, _reason} ->
          {:error, :dispatch_failed}
      end
    else
      {:error, cap} when cap in [:daily_cap, :weekly_cap] ->
        # Cap reached: don't fire, don't drop the workflow — reschedule for the next
        # window so it resumes tomorrow (never fire late).
        seconds = seconds_to_tomorrow()

        case workflow_transaction(tenant, fn ->
               update_state!(state, %{
                 next_action_at: DateTime.add(DateTime.utc_now(), seconds, :second)
               })

               schedule_next!(tenant.id, prospect.id, seconds)
               :ok
             end)
             |> tx_result() do
          :ok ->
            {:cancel, "#{cap} — rescheduled to next window"}

          {:error, reason} ->
            {:error, reason}
        end

      {:error, :missing_like_post} ->
        skip_action(tenant, prospect, state, action, next_stage)

      {:error, :message_draft_not_approved} ->
        update_state(tenant, state, %{paused: true, paused_reason: "awaiting_message_approval"})
        {:cancel, "message draft is not approved — paused for approval"}
    end
  end

  defp dispatch_params(tenant, prospect, %State{pending_draft_id: draft_id}, :message)
       when not is_nil(draft_id) do
    draft = Outreach.get_draft!(tenant, draft_id)

    if draft.status == "approved" and draft.kind == "message" and draft.prospect_id == prospect.id do
      {:ok, %{profile_url: prospect.linkedin_url, message_body: draft.body}}
    else
      {:error, :message_draft_not_approved}
    end
  end

  defp dispatch_params(_tenant, _prospect, _state, :message),
    do: {:error, :message_draft_not_approved}

  defp dispatch_params(_tenant, prospect, _state, :like) do
    case clean_url(prospect.engagement_post_url) do
      nil -> {:error, :missing_like_post}
      post_url -> {:ok, %{profile_url: prospect.linkedin_url, post_url: post_url}}
    end
  end

  defp dispatch_params(_tenant, prospect, _state, _action),
    do: {:ok, %{profile_url: prospect.linkedin_url}}

  defp after_action(tenant, prospect, state, action, next_stage) do
    if action == :connection_request do
      Prospects.update_lifecycle(tenant, prospect, %{
        connection_sent_at: DateTime.utc_now(),
        status: "engaging"
      })
    end

    if next_stage == "done" do
      # The message was just sent — mark the draft dispatched (emits message_sent).
      if state.pending_draft_id do
        draft = Outreach.get_draft!(tenant, state.pending_draft_id)
        Outreach.mark_dispatched(tenant, draft)
      end

      update_state(tenant, state, %{stage: "done", pending_draft_id: nil})
      :ok
    else
      seconds = cadence_seconds()

      workflow_transaction(tenant, fn ->
        update_state!(state, %{
          stage: next_stage,
          next_action_at: DateTime.add(DateTime.utc_now(), seconds, :second)
        })

        schedule_next!(tenant.id, prospect.id, seconds)
        :ok
      end)
      |> tx_result()
    end
  end

  # 3–5 days, randomized (.docs/04 §3: max 1 action / prospect / 3–5 days).
  defp skip_action(tenant, prospect, state, :like, next_stage) do
    seconds = cadence_seconds()

    workflow_transaction(tenant, fn ->
      update_state!(state, %{
        stage: next_stage,
        next_action_at: DateTime.add(DateTime.utc_now(), seconds, :second)
      })

      schedule_next!(tenant.id, prospect.id, seconds)
      :ok
    end)
    |> tx_result()
    |> case do
      :ok -> {:cancel, "no provenance-backed post for like - skipped"}
      other -> other
    end
  end

  defp clean_url(url) when is_binary(url) do
    url
    |> String.trim()
    |> case do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp clean_url(_url), do: nil

  defp cadence_seconds, do: Enum.random(@cadence_min_days..@cadence_max_days) * 86_400

  defp seconds_to_tomorrow, do: 12 * 3600 + Enum.random(0..21_600)
end
