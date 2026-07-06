defmodule NerveWeb.ActionQueueLive do
  @moduledoc """
  The day's operator queue. It shows priority, next safe action, and the reason
  behind each recommendation; humans still execute and approve actions.
  """
  use NerveWeb, :live_view

  alias Nerve.{Pilot, Prospects, Workflows}

  @daily_cap 30

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(daily_cap: @daily_cap, page_title: "Action queue") |> load_queue()}
  end

  @impl true
  def handle_event("start_workflow", %{"id" => id}, socket) do
    tenant = socket.assigns.current_tenant
    prospect = Prospects.get!(tenant, id)

    case Workflows.start_from_queue(tenant, prospect) do
      {:ok, _state} ->
        {:noreply, socket |> put_flash(:info, "Workflow started.") |> load_queue()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, start_error(reason))}
    end
  end

  def handle_event("pause_workflow", %{"id" => id}, socket) do
    tenant = socket.assigns.current_tenant
    prospect = Prospects.get!(tenant, id)

    case Workflows.pause_from_queue(tenant, prospect) do
      {:ok, _state} ->
        {:noreply, socket |> put_flash(:info, "Workflow paused.") |> load_queue()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, workflow_error(reason))}
    end
  end

  def handle_event("resume_workflow", %{"id" => id}, socket) do
    tenant = socket.assigns.current_tenant
    prospect = Prospects.get!(tenant, id)

    case Workflows.resume_from_queue(tenant, prospect) do
      {:ok, _state} ->
        {:noreply, socket |> put_flash(:info, "Workflow resumed.") |> load_queue()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, workflow_error(reason))}
    end
  end

  def handle_event("freeze_workflow", %{"id" => id}, socket) do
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
        Hard cap {@daily_cap} actions/day. Fit prioritizes spend; Warmth earns outreach.
      </:subtitle>
    </.header>

    <section class="mb-5 grid gap-4 lg:grid-cols-[1fr_1fr_1.3fr]">
      <div class="nerve-panel p-4">
        <p class="nerve-kicker">Recommended today</p>

        <p class="mt-1 text-2xl font-semibold text-zinc-950">{length(@queue)}</p>
      </div>

      <div class="nerve-panel p-4">
        <p class="nerve-kicker">Daily cap</p>

        <p class="mt-1 text-2xl font-semibold text-zinc-950">{@daily_cap}</p>
      </div>

      <div class="nerve-panel flex items-center gap-3 p-4">
        <span class="flex size-10 items-center justify-center rounded-lg bg-amber-50 text-amber-700">
          <.icon name="hero-clock" class="size-5" />
        </span>

        <p class="text-sm leading-6 text-zinc-600">
          Pilot runs <strong class="text-zinc-950">below</strong>
          safe limits. Every workflow still respects approvals and quotas.
        </p>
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

      <:col :let={{entry, _i}} label="Reason">{entry.reason}</:col>

      <:col :let={{entry, _i}} label="">
        <div class="flex flex-wrap gap-2">
          <button
            :if={entry.workflow.can_start}
            type="button"
            phx-click="start_workflow"
            phx-value-id={entry.prospect.id}
            class="inline-flex items-center gap-2 rounded-lg bg-zinc-950 px-3 py-2 text-sm font-semibold text-white shadow-sm hover:bg-zinc-800"
          >
            <.icon name="hero-play" class="size-4" /> Start
          </button>

          <button
            :if={entry.workflow.can_pause}
            type="button"
            phx-click="pause_workflow"
            phx-value-id={entry.prospect.id}
            class="inline-flex items-center gap-2 rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm font-semibold text-zinc-700 shadow-sm hover:bg-zinc-50"
          >
            <.icon name="hero-pause" class="size-4" /> Pause
          </button>

          <button
            :if={entry.workflow.can_resume}
            type="button"
            phx-click="resume_workflow"
            phx-value-id={entry.prospect.id}
            class="inline-flex items-center gap-2 rounded-lg bg-zinc-950 px-3 py-2 text-sm font-semibold text-white shadow-sm hover:bg-zinc-800"
          >
            <.icon name="hero-play" class="size-4" /> Resume
          </button>

          <button
            :if={entry.workflow.can_freeze}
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

    queue =
      tenant
      |> Pilot.action_queue()
      |> Enum.map(fn entry ->
        Map.put(entry, :workflow, Workflows.workflow_summary(tenant, entry.prospect.id))
      end)

    assign(socket, queue: queue)
  end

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

  defp workflow_class(:not_started), do: "text-zinc-500"
  defp workflow_class(:running), do: "font-semibold text-blue-700"
  defp workflow_class(:paused), do: "font-semibold text-amber-700"
  defp workflow_class(:done), do: "text-zinc-500"

  defp start_error(:not_startable), do: "This prospect is not startable from the action queue."
  defp start_error(:workflow_paused), do: "This workflow is paused and needs operator attention."
  defp start_error(:workflow_terminal), do: "This workflow is already finished."
  defp start_error(_reason), do: "Could not start workflow."

  defp workflow_error(:workflow_not_started), do: "This workflow has not been started."
  defp workflow_error(:workflow_terminal), do: "This workflow is already finished."
  defp workflow_error(:workflow_not_paused), do: "This workflow is not paused."

  defp workflow_error(:approval_required),
    do: "Approve or reject the pending message draft first."
end
