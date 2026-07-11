defmodule NerveWeb.ActionQueueLive do
  @moduledoc """
  The day's operator queue. It shows priority, next safe action, and the reason
  behind each recommendation; humans still execute and approve actions.
  """
  use NerveWeb, :live_view

  alias Nerve.{Accounts, Outreach, Pilot, Prospects, Scheduler, Workflows}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "Action queue") |> load_queue()}
  end

  @impl true
  def handle_event("start_workflow", %{"id" => id}, socket) do
    with :ok <- authorize(socket, :manage_workflows) do
      start_workflow(id, socket)
    else
      {:error, :unauthorized} -> {:noreply, unauthorized(socket)}
    end
  end

  def handle_event("pause_workflow", %{"id" => id}, socket) do
    with :ok <- authorize(socket, :manage_workflows) do
      pause_workflow(id, socket)
    else
      {:error, :unauthorized} -> {:noreply, unauthorized(socket)}
    end
  end

  def handle_event("resume_workflow", %{"id" => id}, socket) do
    with :ok <- authorize(socket, :manage_workflows) do
      resume_workflow(id, socket)
    else
      {:error, :unauthorized} -> {:noreply, unauthorized(socket)}
    end
  end

  def handle_event("freeze_workflow", %{"id" => id}, socket) do
    with :ok <- authorize(socket, :manage_workflows) do
      freeze_workflow(id, socket)
    else
      {:error, :unauthorized} -> {:noreply, unauthorized(socket)}
    end
  end

  defp start_workflow(id, socket) do
    tenant = socket.assigns.current_tenant
    prospect = Prospects.get!(tenant, id)

    case Workflows.start_from_queue(tenant, prospect) do
      {:ok, _state} ->
        {:noreply, socket |> put_flash(:info, "Workflow started.") |> load_queue()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, start_error(reason))}
    end
  end

  defp pause_workflow(id, socket) do
    tenant = socket.assigns.current_tenant
    prospect = Prospects.get!(tenant, id)

    case Workflows.pause_from_queue(tenant, prospect) do
      {:ok, _state} ->
        {:noreply, socket |> put_flash(:info, "Workflow paused.") |> load_queue()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, workflow_error(reason))}
    end
  end

  defp resume_workflow(id, socket) do
    tenant = socket.assigns.current_tenant
    prospect = Prospects.get!(tenant, id)

    case Workflows.resume_from_queue(tenant, prospect) do
      {:ok, _state} ->
        {:noreply, socket |> put_flash(:info, "Workflow resumed.") |> load_queue()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, workflow_error(reason))}
    end
  end

  defp freeze_workflow(id, socket) do
    tenant = socket.assigns.current_tenant
    prospect = Prospects.get!(tenant, id)

    case Workflows.freeze_from_queue(tenant, prospect) do
      {:ok, _state} ->
        {:noreply, socket |> put_flash(:info, "Workflow frozen.") |> load_queue()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, workflow_error(reason))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Today's action queue
      <:subtitle>
        {@quota.daily_remaining}/{@quota.daily_cap} LinkedIn actions left today. Fit prioritizes
        spend; Warmth earns outreach.
      </:subtitle>
    </.header>

    <section class="mb-5 grid gap-4 lg:grid-cols-[1fr_1fr_1.3fr]">
      <div class="nerve-panel p-4">
        <p class="nerve-kicker">Recommended today</p>

        <p class="mt-1 text-2xl font-semibold text-zinc-950">{length(@queue)}</p>
      </div>

      <div class="nerve-panel p-4">
        <p class="nerve-kicker">LinkedIn actions left</p>

        <p class="mt-1 text-2xl font-semibold text-zinc-950">{@quota.daily_remaining}</p>
        <p class="text-sm text-zinc-500">{@quota.daily_used} used of {@quota.daily_cap}</p>
      </div>

      <div class={["nerve-panel flex items-start gap-3 p-4", quota_panel_class(@quota.status)]}>
        <span class={[
          "flex size-10 items-center justify-center rounded-lg",
          quota_icon_class(@quota.status)
        ]}>
          <.icon name={quota_icon(@quota.status)} class="size-5" />
        </span>

        <div>
          <p class="font-semibold text-zinc-950">{@quota.status_label}</p>
          <p class="text-sm leading-6 text-zinc-600">
            {@quota.weekly_connection_remaining}/{@quota.weekly_connection_cap} connection requests
            left this week.
          </p>
          <p :for={warning <- Enum.take(@quota.warnings, 2)} class="mt-1 text-xs text-zinc-500">
            {warning}
          </p>
        </div>
      </div>
    </section>

    <.table
      id="queue"
      rows={Enum.with_index(@queue, 1)}
    >
      <:col :let={{_entry, i}} label="#">{i}</:col>

      <:col :let={{entry, _i}} label="Name">
        <.link
          navigate={~p"/prospects/#{entry.prospect.id}"}
          class="font-medium text-zinc-900 hover:underline"
        >
          {entry.prospect.full_name || "-"}
        </.link>
      </:col>

      <:col :let={{entry, _i}} label="Priority">
        <span class={category_class(entry.category)}>{category_label(entry.category)}</span>
      </:col>

      <:col :let={{entry, _i}} label="Fit">
        <span class="font-semibold text-zinc-900">
          {entry.prospect.fit_score} ({entry.prospect.fit_band})
        </span>
      </:col>

      <:col :let={{entry, _i}} label="Warmth">
        <span class="font-semibold text-amber-700">{entry.prospect.warmth_score}</span>
      </:col>

      <:col :let={{entry, _i}} label="Workflow">
        <span class={workflow_class(entry.workflow.status)}>{entry.workflow.label}</span>
      </:col>

      <:col :let={{entry, _i}} label="Next tick">{entry.workflow.next_action_label}</:col>

      <:col :let={{entry, _i}} label="Next step">{entry.next_action}</:col>

      <:col :let={{entry, _i}} label="Approval">
        <div class="min-w-36">
          <.link
            :if={entry.pending_draft}
            navigate={~p"/approvals/#{entry.pending_draft.id}"}
            class="inline-flex items-center gap-2 rounded-lg bg-amber-50 px-2 py-1 text-xs font-semibold text-amber-800 ring-1 ring-amber-200 hover:bg-amber-100"
          >
            <.icon name="hero-pencil-square" class="size-4" />
            {pending_draft_label(entry.pending_draft)}
          </.link>

          <span
            :if={is_nil(entry.pending_draft)}
            class="inline-flex items-center gap-2 rounded-lg bg-zinc-50 px-2 py-1 text-xs font-semibold text-zinc-500 ring-1 ring-zinc-200"
          >
            <.icon name="hero-check-circle" class="size-4" /> No pending draft
          </span>
        </div>
      </:col>

      <:col :let={{entry, _i}} label="Decision">
        <div class="max-w-xl">
          <div class="flex flex-wrap items-center gap-2">
            <span class={action_level_class(entry.decision.action_level)}>
              {action_level_label(entry.decision.action_level)}
            </span>
            <span class="font-medium text-zinc-900">{entry.decision.summary}</span>
          </div>

          <p class="mt-1 text-xs leading-5 text-zinc-500">{entry.reason}</p>

          <div class="mt-2 flex flex-wrap gap-1">
            <span
              :for={signal <- decision_signals(entry)}
              class="inline-flex rounded-md bg-zinc-50 px-2 py-1 text-xs font-medium text-zinc-600 ring-1 ring-zinc-200"
            >
              {signal}
            </span>
          </div>

          <p :if={first_risk(entry)} class="mt-2 text-xs font-medium text-rose-700">
            {first_risk(entry)}
          </p>
        </div>
      </:col>

      <:col :let={{entry, _i}} label="">
        <div class="flex flex-wrap gap-2">
          <.link
            navigate={~p"/prospects/#{entry.prospect.id}"}
            class="inline-flex items-center gap-2 rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm font-semibold text-zinc-700 shadow-sm hover:bg-zinc-50"
          >
            <.icon name="hero-user-circle" class="size-4" /> Open
          </.link>

          <.link
            :if={entry.pending_draft}
            navigate={~p"/approvals/#{entry.pending_draft.id}"}
            class="inline-flex items-center gap-2 rounded-lg bg-amber-500 px-3 py-2 text-sm font-semibold text-white shadow-sm hover:bg-amber-400"
          >
            <.icon name="hero-pencil-square" class="size-4" /> Review draft
          </.link>

          <button
            :if={
              is_nil(entry.pending_draft) and entry.workflow.can_start and @can_manage_workflows and
                is_nil(@quota.blocked_reason)
            }
            type="button"
            phx-click="start_workflow"
            phx-value-id={entry.prospect.id}
            class="inline-flex items-center gap-2 rounded-lg bg-zinc-950 px-3 py-2 text-sm font-semibold text-white shadow-sm hover:bg-zinc-800"
          >
            <.icon name="hero-play" class="size-4" /> Start
          </button>

          <button
            :if={
              is_nil(entry.pending_draft) and entry.workflow.can_start and @can_manage_workflows and
                not is_nil(@quota.blocked_reason)
            }
            type="button"
            disabled
            class="inline-flex cursor-not-allowed items-center gap-2 rounded-lg bg-zinc-200 px-3 py-2 text-sm font-semibold text-zinc-500"
          >
            <.icon name="hero-pause-circle" class="size-4" /> Quota paused
          </button>

          <button
            :if={is_nil(entry.pending_draft) and entry.workflow.can_pause and @can_manage_workflows}
            type="button"
            phx-click="pause_workflow"
            phx-value-id={entry.prospect.id}
            class="inline-flex items-center gap-2 rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm font-semibold text-zinc-700 shadow-sm hover:bg-zinc-50"
          >
            <.icon name="hero-pause" class="size-4" /> Pause
          </button>

          <button
            :if={is_nil(entry.pending_draft) and entry.workflow.can_resume and @can_manage_workflows}
            type="button"
            phx-click="resume_workflow"
            phx-value-id={entry.prospect.id}
            class="inline-flex items-center gap-2 rounded-lg bg-zinc-950 px-3 py-2 text-sm font-semibold text-white shadow-sm hover:bg-zinc-800"
          >
            <.icon name="hero-play" class="size-4" /> Resume
          </button>

          <button
            :if={entry.workflow.can_freeze and @can_manage_workflows}
            type="button"
            phx-click="freeze_workflow"
            phx-value-id={entry.prospect.id}
            class="inline-flex items-center gap-2 rounded-lg border border-rose-200 bg-white px-3 py-2 text-sm font-semibold text-rose-700 shadow-sm hover:bg-rose-50"
          >
            <.icon name="hero-no-symbol" class="size-4" /> Freeze
          </button>
        </div>
      </:col>
    </.table>
    """
  end

  defp load_queue(socket) do
    tenant = socket.assigns.current_tenant

    entries = Pilot.action_queue(tenant)
    pending_drafts = Outreach.pending_for_prospects(tenant, Enum.map(entries, & &1.prospect.id))

    queue =
      Enum.map(entries, fn entry ->
        entry
        |> Map.put(:workflow, Workflows.workflow_summary(tenant, entry.prospect.id))
        |> Map.put(:pending_draft, Map.get(pending_drafts, entry.prospect.id))
      end)

    assign(socket,
      queue: queue,
      quota: Scheduler.quota_status(tenant.id),
      can_manage_workflows: Accounts.can?(socket.assigns.current_user, :manage_workflows)
    )
  end

  defp authorize(socket, permission) do
    if Accounts.can?(socket.assigns.current_user, permission),
      do: :ok,
      else: {:error, :unauthorized}
  end

  defp unauthorized(socket),
    do: put_flash(socket, :error, "You do not have permission for this action.")

  defp category_label(:ready_for_outreach), do: "Ready for outreach"
  defp category_label(:needs_connection), do: "Needs connection"
  defp category_label(:warming_up), do: "Warming up"
  defp category_label(:low_fit), do: "Low Fit"
  defp category_label(:paused_or_done), do: "Paused or done"

  defp category_class(:ready_for_outreach),
    do:
      "inline-flex rounded-md bg-emerald-50 px-2 py-1 text-xs font-semibold text-emerald-700 ring-1 ring-emerald-200"

  defp category_class(:needs_connection),
    do:
      "inline-flex rounded-md bg-blue-50 px-2 py-1 text-xs font-semibold text-blue-700 ring-1 ring-blue-200"

  defp category_class(:warming_up),
    do:
      "inline-flex rounded-md bg-amber-50 px-2 py-1 text-xs font-semibold text-amber-800 ring-1 ring-amber-200"

  defp category_class(:low_fit),
    do:
      "inline-flex rounded-md bg-zinc-100 px-2 py-1 text-xs font-semibold text-zinc-500 ring-1 ring-zinc-200"

  defp category_class(:paused_or_done),
    do:
      "inline-flex rounded-md bg-zinc-100 px-2 py-1 text-xs font-semibold text-zinc-500 ring-1 ring-zinc-200"

  defp action_level_label(:act_now), do: "Act now"
  defp action_level_label(:prepare), do: "Prepare"
  defp action_level_label(:wait), do: "Wait"
  defp action_level_label(:hold), do: "Hold"
  defp action_level_label(:stop), do: "Stop"

  defp action_level_class(:act_now),
    do:
      "inline-flex rounded-md bg-emerald-50 px-2 py-1 text-xs font-semibold text-emerald-700 ring-1 ring-emerald-200"

  defp action_level_class(:prepare),
    do:
      "inline-flex rounded-md bg-blue-50 px-2 py-1 text-xs font-semibold text-blue-700 ring-1 ring-blue-200"

  defp action_level_class(:wait),
    do:
      "inline-flex rounded-md bg-amber-50 px-2 py-1 text-xs font-semibold text-amber-800 ring-1 ring-amber-200"

  defp action_level_class(:hold),
    do:
      "inline-flex rounded-md bg-zinc-100 px-2 py-1 text-xs font-semibold text-zinc-500 ring-1 ring-zinc-200"

  defp action_level_class(:stop),
    do:
      "inline-flex rounded-md bg-rose-50 px-2 py-1 text-xs font-semibold text-rose-700 ring-1 ring-rose-200"

  defp decision_signals(entry) do
    Enum.take(entry.decision.fit_reasons, 2) ++ Enum.take(entry.decision.warmth_reasons, 2)
  end

  defp first_risk(entry), do: List.first(entry.decision.risk_flags)

  defp pending_draft_label(%{kind: kind}), do: "Review #{kind}"

  defp workflow_class(:not_started), do: "text-zinc-500"
  defp workflow_class(:running), do: "font-semibold text-blue-700"
  defp workflow_class(:paused), do: "font-semibold text-amber-700"
  defp workflow_class(:done), do: "text-zinc-500"

  defp start_error(:not_startable), do: "This prospect is not startable from the action queue."
  defp start_error(:workflow_paused), do: "This workflow is paused and needs operator attention."
  defp start_error(:workflow_terminal), do: "This workflow is already finished."
  defp start_error(:daily_cap), do: "Daily LinkedIn action quota is reached."
  defp start_error(:weekly_cap), do: "Weekly connection-request quota is reached."
  defp start_error(_reason), do: "Could not start workflow."

  defp workflow_error(:workflow_not_started), do: "This workflow has not been started."
  defp workflow_error(:workflow_terminal), do: "This workflow is already finished."
  defp workflow_error(:workflow_not_paused), do: "This workflow is not paused."
  defp workflow_error(:daily_cap), do: "Daily LinkedIn action quota is reached."
  defp workflow_error(:weekly_cap), do: "Weekly connection-request quota is reached."

  defp workflow_error(:approval_required),
    do: "Approve or reject the pending message draft first."

  defp quota_panel_class(:blocked), do: "border-rose-200 bg-rose-50"
  defp quota_panel_class(:watch), do: "border-amber-200 bg-amber-50"
  defp quota_panel_class(_status), do: "border-emerald-200 bg-emerald-50"

  defp quota_icon_class(:blocked), do: "bg-white text-rose-700"
  defp quota_icon_class(:watch), do: "bg-white text-amber-700"
  defp quota_icon_class(_status), do: "bg-white text-emerald-700"

  defp quota_icon(:blocked), do: "hero-no-symbol"
  defp quota_icon(:watch), do: "hero-clock"
  defp quota_icon(_status), do: "hero-shield-check"
end
