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
      Nerve.BrowserOps,
      Nerve.Scheduler,
      Nerve.Pilot
    ],
    exports: [Supervisor, ActionWorker]

  require Logger
  alias Nerve.{Repo, Tenancy, Prospects, Scoring, Outreach, BrowserOps, Scheduler, Pilot}
  alias Nerve.Tenancy.Tenant
  alias Nerve.Prospects.Prospect
  alias Nerve.Workflows.{State, ProspectServer, ActionWorker}

  @cadence_min_days 3
  @cadence_max_days 5
  @warmth_recheck_seconds 6 * 3600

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

  # --- The driver (called by the ActionWorker at execution time) ------------

  @doc """
  Runs the current stage for a prospect. The caller (ActionWorker) has already
  confirmed the prospect is in-window and not paused. Returns `:ok` (handled,
  possibly rescheduled), `{:cancel, reason}` (drop this tick), or `{:error, _}`
  (let Oban retry with backoff).
  """
  @spec run_step(Tenant.t(), Prospect.t(), State.t()) :: :ok | {:cancel, String.t()} | {:error, term()}
  def run_step(%Tenant{} = tenant, %Prospect{} = prospect, %State{} = state) do
    case stage_plan(prospect, state) do
      {:action, action, next_stage} ->
        do_action(tenant, prospect, state, action, next_stage)

      {:wait, seconds} ->
        update_state(tenant, state, %{next_action_at: DateTime.add(DateTime.utc_now(), seconds, :second)})
        enqueue_next(tenant.id, prospect.id, seconds)
        :ok

      {:draft_and_pause, :message} ->
        {:ok, draft} = Pilot.draft_message(tenant, prospect)
        update_state(tenant, state, %{paused: true, paused_reason: "awaiting_message_approval", pending_draft_id: draft.id})
        :ok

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
      update_state(tenant, state, %{paused: false, paused_reason: nil, stage: "outreach_send"})
      enqueue_next(tenant.id, prospect_id, 0)
      :ok
    else
      :ignore
    end
  end

  # --- Stage machine ---------------------------------------------------------

  # Strict sequence — never skip ahead on a cold profile (.docs/04 §3).
  defp stage_plan(_prospect, %State{stage: "follow"}), do: {:action, :follow, "like"}
  defp stage_plan(_prospect, %State{stage: "like"}), do: {:action, :like, "connect"}
  defp stage_plan(_prospect, %State{stage: "connect"}), do: {:action, :connection_request, "wait_warmth"}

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
    update_state(tenant, state, %{stage: next_stage})
    enqueue_next(tenant.id, state.prospect_id, 0)
    :ok
  end

  defp do_action(tenant, prospect, state, action, next_stage) do
    case Scheduler.reserve(tenant.id, action) do
      :ok ->
        case BrowserOps.dispatch(tenant, prospect, action, %{profile_url: prospect.linkedin_url}) do
          {:ok, :done} ->
            after_action(tenant, prospect, state, action, next_stage)
            :ok

          {:error, {:reauth_required, _health}} ->
            update_state(tenant, state, %{paused: true, paused_reason: "session_reauth_required"})
            {:cancel, "session needs re-auth — paused for ops"}

          {:error, _reason} ->
            {:error, :dispatch_failed}
        end

      {:error, cap} ->
        # Cap reached: don't fire, don't drop the workflow — reschedule for the next
        # window so it resumes tomorrow (never fire late).
        enqueue_next(tenant.id, prospect.id, seconds_to_tomorrow())
        {:cancel, "#{cap} — rescheduled to next window"}
    end
  end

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
    else
      update_state(tenant, state, %{stage: next_stage})
      enqueue_next(tenant.id, prospect.id, cadence_seconds())
    end
  end

  # 3–5 days, randomized (.docs/04 §3: max 1 action / prospect / 3–5 days).
  defp cadence_seconds, do: Enum.random(@cadence_min_days..@cadence_max_days) * 86_400

  defp seconds_to_tomorrow, do: 12 * 3600 + Enum.random(0..21_600)
end
