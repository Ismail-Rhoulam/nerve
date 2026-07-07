defmodule NerveWeb.ProspectLive do
  @moduledoc "Per-prospect operator workspace: scores, event history, and draft/reply actions."
  use NerveWeb, :live_view

  alias Nerve.{Events, Outreach, Pilot, Prospects, Scoring}

  @workflow_event_types ~w(workflow_started workflow_paused workflow_resumed workflow_frozen)

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    tenant = socket.assigns.current_tenant
    prospect = Prospects.get!(tenant, id)

    {:ok,
     socket
     |> assign(page_title: prospect.full_name || "Prospect", prospect: prospect)
     |> assign(comment_form: to_form(%{"post_content" => "", "post_url" => ""}))
     |> assign(reply_form: to_form(%{"reply" => ""}))
     |> load_history()}
  end

  defp load_history(socket) do
    history = Events.history(socket.assigns.prospect.prospect_ref, limit: 50)

    socket
    |> assign(history: history)
    |> assign(score_summary: score_summary(history))
    |> assign(workflow_audit: workflow_audit(history))
  end

  @impl true
  def handle_event("rescore", _params, socket) do
    %{current_tenant: tenant, prospect: prospect} = socket.assigns
    {:ok, prospect} = Scoring.score_fit(tenant, prospect)
    {:ok, %{prospect: prospect}} = Scoring.score_warmth(tenant, prospect)

    {:noreply,
     socket |> assign(prospect: prospect) |> put_flash(:info, "Rescored.") |> load_history()}
  end

  def handle_event("draft_message", _params, socket) do
    %{current_tenant: tenant, prospect: prospect} = socket.assigns

    if Scoring.outreach_eligible?(prospect) do
      {:ok, _draft} = Pilot.draft_message(tenant, prospect)
      {:noreply, put_flash(socket, :info, "Message drafted - see Approvals.")}
    else
      {:noreply,
       put_flash(
         socket,
         :error,
         "Not outreach-eligible: needs Fit >= 50 AND Warmth >= 40 AND connected."
       )}
    end
  end

  def handle_event("draft_comment", %{"post_content" => content} = params, socket)
      when content != "" do
    %{current_tenant: tenant, prospect: prospect} = socket.assigns
    {:ok, _draft} = Pilot.draft_comment(tenant, prospect, content, params["post_url"])
    {:noreply, put_flash(socket, :info, "Comment drafted - see Approvals.")}
  end

  def handle_event("draft_comment", _params, socket),
    do: {:noreply, put_flash(socket, :error, "Paste the post content first.")}

  def handle_event("record_reply", %{"reply" => reply}, socket) when reply != "" do
    %{current_tenant: tenant, prospect: prospect} = socket.assigns
    {:ok, classification} = Outreach.record_reply(tenant, prospect, nil, reply)

    flash =
      if classification == :buying_intent,
        do: "Buying intent - SQL handoff fired; the system has stopped touching the thread.",
        else: "Reply recorded (#{classification})."

    {:noreply,
     socket
     |> assign(prospect: Prospects.get!(tenant, prospect.id))
     |> put_flash(:info, flash)
     |> load_history()}
  end

  def handle_event("record_reply", _params, socket),
    do: {:noreply, put_flash(socket, :error, "Paste the reply text first.")}

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      {@prospect.full_name || "Prospect"}
      <:subtitle>{@prospect.title} - {@prospect.company_name}</:subtitle>

      <:actions>
        <.button phx-click="rescore">
          <.icon name="hero-arrow-path" class="size-4" /> Rescore
        </.button>
      </:actions>
    </.header>

    <div class="grid gap-6 lg:grid-cols-3">
      <div class="space-y-4 lg:col-span-1">
        <section class="nerve-panel p-4 text-sm">
          <p class="nerve-kicker mb-3">Current state</p>

          <div class="grid grid-cols-2 gap-3">
            <div class="rounded-lg bg-zinc-50 p-3">
              <span class="text-xs font-medium text-zinc-500">Fit</span>
              <div class="mt-1 font-semibold text-zinc-950">
                {@prospect.fit_score || "-"} {band(@prospect.fit_band)}
              </div>
            </div>

            <div class="rounded-lg bg-amber-50 p-3">
              <span class="text-xs font-medium text-amber-700">Warmth</span>
              <div class="mt-1 font-semibold text-amber-800">{@prospect.warmth_score || 0}</div>
            </div>
          </div>

          <div class="mt-4 space-y-2">
            <.fact label="Connected" value={if @prospect.connected, do: "yes", else: "no"} />
            <.fact label="Status" value={@prospect.status} />
            <.fact
              label="Eligible"
              value={if Scoring.outreach_eligible?(@prospect), do: "yes", else: "no"}
            />
          </div>
        </section>

        <section :if={@score_summary.discovery} class="nerve-panel p-4 text-sm">
          <h3 class="mb-3 text-sm font-semibold text-zinc-900">Discovery source</h3>

          <div class="space-y-2">
            <.fact label="Source" value={humanize(@score_summary.discovery["source"])} />
            <.fact label="Signal" value={humanize(@score_summary.discovery["signal_type"])} />
            <.fact label="Where" value={humanize(@score_summary.discovery["source_band"])} />
            <.fact
              label="Reason"
              value={humanize(@score_summary.discovery["discovery_reason"])}
            />
          </div>
        </section>

        <section :if={@score_summary.fit} class="nerve-panel p-4 text-sm">
          <h3 class="mb-3 text-sm font-semibold text-zinc-900">Fit explanation</h3>

          <div class="space-y-2">
            <.fact label="Score band" value={@score_summary.fit["fit_score_band"]} />
            <.fact label="Role" value={@score_summary.fit["role_match"]} />
            <.fact label="Company size" value={@score_summary.fit["company_size_match"]} />
            <.fact label="Industry" value={@score_summary.fit["industry_match"]} />
            <.fact label="Geo/language" value={@score_summary.fit["geo_lang_match"]} />
            <.fact label="Activity" value={@score_summary.fit["activity_level"]} />
            <.fact label="Intent" value={@score_summary.fit["intent_signal_level"]} />
          </div>
        </section>

        <section :if={@score_summary.warmth} class="nerve-panel p-4 text-sm">
          <h3 class="mb-3 text-sm font-semibold text-zinc-900">Warmth explanation</h3>

          <div class="space-y-2">
            <.fact label="Score band" value={@score_summary.warmth["warmth_score_band"]} />
            <.fact label="Eligible" value={yes_no(@score_summary.warmth["warmth_eligible"])} />
            <.fact label="Priority" value={yes_no(@score_summary.warmth["priority"])} />
            <.fact label="Threshold" value={@score_summary.warmth["threshold_kind"]} />
          </div>
        </section>

        <.button phx-click="draft_message" class="w-full">
          <.icon name="hero-envelope" class="size-4" /> Draft outreach message
        </.button>

        <.form for={@comment_form} phx-submit="draft_comment" class="nerve-panel space-y-3 p-4">
          <.input
            field={@comment_form[:post_content]}
            type="textarea"
            label="Post content (comment context - post only)"
            rows="3"
          /> <.input field={@comment_form[:post_url]} type="text" label="Post URL (optional)" />
          <.button type="submit" class="w-full">
            <.icon name="hero-chat-bubble-left" class="size-4" /> Draft comment
          </.button>
        </.form>

        <.form for={@reply_form} phx-submit="record_reply" class="nerve-panel space-y-3 p-4">
          <.input
            field={@reply_form[:reply]}
            type="textarea"
            label="Record an inbound reply"
            rows="2"
          />
          <.button type="submit" class="w-full">
            <.icon name="hero-inbox-arrow-down" class="size-4" /> Classify + record
          </.button>
        </.form>
      </div>

      <div class="space-y-6 lg:col-span-2">
        <section>
          <h3 class="mb-2 text-sm font-semibold text-zinc-700">Workflow audit</h3>

          <div
            :if={Enum.empty?(@workflow_audit)}
            class="rounded-lg border border-dashed border-zinc-300 bg-white px-4 py-3 text-sm text-zinc-500"
          >
            No workflow actions yet.
          </div>

          <div :if={!Enum.empty?(@workflow_audit)} class="nerve-panel divide-y divide-zinc-100">
            <div :for={entry <- @workflow_audit} class="px-4 py-3">
              <div class="flex items-center justify-between gap-4">
                <span class="text-sm font-semibold text-zinc-950">{entry.action}</span>
                <span class="text-xs text-zinc-500">
                  {Calendar.strftime(entry.event.occurred_at, "%b %d %H:%M")}
                </span>
              </div>

              <div class="mt-1 flex flex-wrap gap-x-4 gap-y-1 text-xs text-zinc-500">
                <span>Stage: {entry.stage}</span> <span>Status: {entry.status}</span>
                <span :if={entry.reason != "-"}>Reason: {entry.reason}</span>
              </div>
            </div>
          </div>
        </section>

        <section>
          <h3 class="mb-2 text-sm font-semibold text-zinc-700">
            Event history (Plane B - append-only)
          </h3>

          <.table id="history" rows={@history}>
            <:col :let={event} label="When">
              {Calendar.strftime(event.occurred_at, "%b %d %H:%M")}
            </:col>

            <:col :let={event} label="Event">{String.replace(event.event_type, "_", " ")}</:col>

            <:col :let={event} label="Fit">{event.fit_score}</:col>

            <:col :let={event} label="Warmth">{event.warmth_score}</:col>
          </.table>
        </section>
      </div>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true

  defp fact(assigns) do
    ~H"""
    <div class="flex items-center justify-between gap-4">
      <span class="text-zinc-500">{@label}</span>
      <span class="font-medium text-zinc-950">{@value || "-"}</span>
    </div>
    """
  end

  defp score_summary(history) do
    %{
      discovery: latest_payload(history, "suspect_imported"),
      fit: latest_payload(history, "fit_scored"),
      warmth: latest_payload(history, "warmth_threshold_crossed")
    }
  end

  defp workflow_audit(history) do
    history
    |> Enum.filter(&(&1.event_type in @workflow_event_types))
    |> Enum.map(fn event ->
      payload = event.payload || %{}

      %{
        event: event,
        action: workflow_action(event.event_type),
        stage: humanize(payload["stage"]),
        status: humanize(payload["workflow_status"]),
        reason: payload["pause_reason"] || "-"
      }
    end)
  end

  defp latest_payload(history, event_type) do
    case Enum.find(history, &(&1.event_type == event_type)) do
      nil -> nil
      event -> event.payload || %{}
    end
  end

  defp yes_no(true), do: "yes"
  defp yes_no(false), do: "no"
  defp yes_no(value), do: value

  defp workflow_action("workflow_started"), do: "Started"
  defp workflow_action("workflow_paused"), do: "Paused"
  defp workflow_action("workflow_resumed"), do: "Resumed"
  defp workflow_action("workflow_frozen"), do: "Frozen"
  defp workflow_action(event_type), do: humanize(event_type)

  defp humanize(nil), do: "-"

  defp humanize(value) when is_binary(value) do
    value
    |> String.replace("_", " ")
    |> String.capitalize()
  end

  defp band(nil), do: ""
  defp band(value), do: "(#{value})"
end
