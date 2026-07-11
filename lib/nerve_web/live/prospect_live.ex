defmodule NerveWeb.ProspectLive do
  @moduledoc "Per-prospect operator workspace: scores, event history, and the draft/reply actions."
  use NerveWeb, :live_view

  alias Nerve.{Pilot, Prospects, Scoring, Events, Outreach}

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
    assign(socket, history: history)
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
      {:noreply, put_flash(socket, :info, "Message drafted — see Approvals.")}
    else
      {:noreply,
       put_flash(
         socket,
         :error,
         "Not outreach-eligible: needs Fit ≥ 50 AND Warmth ≥ 40 AND connected."
       )}
    end
  end

  def handle_event("draft_comment", %{"post_content" => content} = p, socket)
      when content != "" do
    %{current_tenant: tenant, prospect: prospect} = socket.assigns
    {:ok, _draft} = Pilot.draft_comment(tenant, prospect, content, p["post_url"])
    {:noreply, put_flash(socket, :info, "Comment drafted — see Approvals.")}
  end

  def handle_event("draft_comment", _p, socket),
    do: {:noreply, put_flash(socket, :error, "Paste the post content first.")}

  def handle_event("record_reply", %{"reply" => reply}, socket) when reply != "" do
    %{current_tenant: tenant, prospect: prospect} = socket.assigns
    {:ok, classification} = Outreach.record_reply(tenant, prospect, nil, reply)

    flash =
      if classification == :buying_intent,
        do: "Buying intent — SQL handoff fired; the system has stopped touching the thread.",
        else: "Reply recorded (#{classification})."

    {:noreply,
     socket
     |> assign(prospect: Prospects.get!(tenant, prospect.id))
     |> put_flash(:info, flash)
     |> load_history()}
  end

  def handle_event("record_reply", _p, socket),
    do: {:noreply, put_flash(socket, :error, "Paste the reply text first.")}

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      {@prospect.full_name || "Prospect"}
      <:subtitle>{@prospect.title} · {@prospect.company_name}</:subtitle>
      <:actions>
        <.button phx-click="rescore">Rescore</.button>
      </:actions>
    </.header>

    <div class="mt-4 grid gap-6 lg:grid-cols-3">
      <div class="space-y-4 lg:col-span-1">
        <div class="rounded-xl border border-zinc-200 bg-white p-4 text-sm">
          <div class="flex justify-between">
            <span class="text-zinc-500">Fit</span><span>{@prospect.fit_score} ({@prospect.fit_band})</span>
          </div>
          <div class="flex justify-between">
            <span class="text-zinc-500">Warmth</span><span>{@prospect.warmth_score}</span>
          </div>
          <div class="flex justify-between">
            <span class="text-zinc-500">Connected</span><span>{if @prospect.connected,
              do: "yes",
              else: "no"}</span>
          </div>
          <div class="flex justify-between">
            <span class="text-zinc-500">Status</span><span>{@prospect.status}</span>
          </div>
          <div class="flex justify-between">
            <span class="text-zinc-500">Eligible</span><span>{if Scoring.outreach_eligible?(
                                                                   @prospect
                                                                 ),
                                                                 do: "yes 🎯",
                                                                 else: "no"}</span>
          </div>
        </div>

        <.button phx-click="draft_message" class="w-full justify-center">Draft outreach message</.button>

        <.form
          for={@comment_form}
          phx-submit="draft_comment"
          class="space-y-2 rounded-xl border border-zinc-200 bg-white p-4"
        >
          <.input
            field={@comment_form[:post_content]}
            type="textarea"
            label="Post content (comment context — post only)"
            rows="3"
          />
          <.input field={@comment_form[:post_url]} type="text" label="Post URL (optional)" />
          <.button type="submit" class="w-full justify-center">Draft comment</.button>
        </.form>

        <.form
          for={@reply_form}
          phx-submit="record_reply"
          class="space-y-2 rounded-xl border border-zinc-200 bg-white p-4"
        >
          <.input
            field={@reply_form[:reply]}
            type="textarea"
            label="Record an inbound reply"
            rows="2"
          />
          <.button type="submit" class="w-full justify-center">Classify + record</.button>
        </.form>
      </div>

      <div class="lg:col-span-2">
        <h3 class="mb-2 text-sm font-semibold text-zinc-700">
          Event history (Plane B — append-only)
        </h3>
        <.table id="history" rows={@history}>
          <:col :let={e} label="When">{Calendar.strftime(e.occurred_at, "%b %d %H:%M")}</:col>
          <:col :let={e} label="Event">{String.replace(e.event_type, "_", " ")}</:col>
          <:col :let={e} label="Fit">{e.fit_score}</:col>
          <:col :let={e} label="Warmth">{e.warmth_score}</:col>
        </.table>
      </div>
    </div>
    """
  end
end
