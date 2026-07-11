defmodule NerveWeb.ProspectLive do
  @moduledoc "Per-prospect operator workspace: scores, event history, and draft/reply actions."
  use NerveWeb, :live_view

  alias Nerve.{Accounts, CRM, Events, Outreach, Pilot, Prospects, Scoring}

  @workflow_event_types ~w(workflow_started workflow_paused workflow_resumed workflow_frozen)

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    tenant = socket.assigns.current_tenant
    prospect = Prospects.get!(tenant, id)

    {:ok,
     socket
     |> assign(
       page_title: prospect.full_name || "Prospect",
       prospect: prospect,
       can_manage_prospects: Accounts.can?(socket.assigns.current_user, :manage_prospects),
       can_manage_integrations: Accounts.can?(socket.assigns.current_user, :manage_integrations)
     )
     |> assign(comment_form: to_form(%{"post_content" => "", "post_url" => ""}))
     |> assign(reply_form: to_form(%{"reply" => ""}))
     |> load_history()}
  end

  defp load_history(socket) do
    history = Events.history(socket.assigns.prospect.prospect_ref, limit: 50)
    priority_entry = Prospects.priority_entry(socket.assigns.prospect)

    socket
    |> assign(history: history)
    |> assign(score_summary: score_summary(history))
    |> assign(workflow_audit: workflow_audit(history))
    |> assign(priority_entry: priority_entry)
    |> assign(decision: priority_entry.decision)
    |> assign(event_metrics: event_metrics(history))
    |> assign(event_timeline: event_timeline(history))
    |> assign(
      pending_draft:
        Outreach.pending_for_prospect(socket.assigns.current_tenant, socket.assigns.prospect)
    )
  end

  @impl true
  def handle_event("rescore", _params, socket) do
    with :ok <- authorize(socket, :manage_prospects) do
      rescore(socket)
    else
      {:error, :unauthorized} -> {:noreply, unauthorized(socket)}
    end
  end

  def handle_event("draft_message", _params, socket) do
    with :ok <- authorize(socket, :manage_prospects) do
      draft_message(socket)
    else
      {:error, :unauthorized} -> {:noreply, unauthorized(socket)}
    end
  end

  def handle_event("draft_comment", %{"post_content" => content} = params, socket)
      when content != "" do
    with :ok <- authorize(socket, :manage_prospects) do
      draft_comment(params, socket)
    else
      {:error, :unauthorized} -> {:noreply, unauthorized(socket)}
    end
  end

  def handle_event("draft_comment", _params, socket),
    do: {:noreply, put_flash(socket, :error, "Paste the post content first.")}

  def handle_event("record_reply", %{"reply" => reply}, socket) when reply != "" do
    with :ok <- authorize(socket, :manage_prospects) do
      record_reply(reply, socket)
    else
      {:error, :unauthorized} -> {:noreply, unauthorized(socket)}
    end
  end

  def handle_event("record_reply", _params, socket),
    do: {:noreply, put_flash(socket, :error, "Paste the reply text first.")}

  def handle_event("mark_sql_handoff", params, socket) do
    with :ok <- authorize(socket, :manage_prospects) do
      mark_sql_handoff(params, socket)
    else
      {:error, :unauthorized} -> {:noreply, unauthorized(socket)}
    end
  end

  def handle_event("sync_crm", _params, socket) do
    with :ok <- authorize(socket, :manage_integrations) do
      sync_crm(socket)
    else
      {:error, :unauthorized} -> {:noreply, unauthorized(socket)}
    end
  end

  defp rescore(socket) do
    %{current_tenant: tenant, prospect: prospect} = socket.assigns
    {:ok, prospect} = Scoring.score_fit(tenant, prospect)
    {:ok, %{prospect: prospect}} = Scoring.score_warmth(tenant, prospect)

    {:noreply,
     socket |> assign(prospect: prospect) |> put_flash(:info, "Rescored.") |> load_history()}
  end

  defp draft_message(socket) do
    %{current_tenant: tenant, prospect: prospect} = socket.assigns

    cond do
      socket.assigns.pending_draft ->
        {:noreply,
         put_flash(socket, :error, "Review the pending draft before creating another one.")}

      Scoring.outreach_eligible?(prospect) ->
        {:ok, _draft} = Pilot.draft_message(tenant, prospect)

        {:noreply,
         socket |> put_flash(:info, "Message drafted - see Approvals.") |> load_history()}

      true ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Not outreach-eligible: needs Fit >= 50 AND Warmth >= 40 AND connected."
         )}
    end
  end

  defp draft_comment(%{"post_content" => content} = params, socket) do
    %{current_tenant: tenant, prospect: prospect} = socket.assigns

    if socket.assigns.pending_draft do
      {:noreply,
       put_flash(socket, :error, "Review the pending draft before creating another one.")}
    else
      {:ok, _draft} = Pilot.draft_comment(tenant, prospect, content, params["post_url"])
      {:noreply, socket |> put_flash(:info, "Comment drafted - see Approvals.") |> load_history()}
    end
  end

  defp record_reply(reply, socket) do
    %{current_tenant: tenant, prospect: prospect} = socket.assigns

    case Outreach.record_reply(tenant, prospect, nil, reply) do
      {:ok, classification} ->
        flash =
          if classification == :buying_intent,
            do: "Buying intent - SQL handoff fired; the system has stopped touching the thread.",
            else: "Reply recorded (#{classification})."

        {:noreply,
         socket
         |> assign(prospect: Prospects.get!(tenant, prospect.id))
         |> put_flash(:info, flash)
         |> load_history()}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not record this reply.")}
    end
  end

  defp mark_sql_handoff(params, socket) do
    %{current_tenant: tenant, prospect: prospect} = socket.assigns

    attrs =
      Map.merge(params, %{
        "source" => "operator"
      })

    case Prospects.mark_sql_handoff(tenant, prospect, attrs) do
      {:ok, updated} ->
        case CRM.enqueue_sync(tenant, updated) do
          {:ok, _job_or_skip} ->
            {:noreply,
             socket
             |> assign(prospect: updated)
             |> put_flash(:info, "Prospect marked SQL-ready for CRM.")
             |> load_history()}

          {:error, _reason} ->
            {:noreply,
             socket
             |> assign(prospect: updated)
             |> put_flash(:error, "Prospect marked SQL-ready, but CRM sync could not be queued.")
             |> load_history()}
        end

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not mark this prospect SQL-ready.")}
    end
  end

  defp sync_crm(socket) do
    %{current_tenant: tenant, prospect: prospect} = socket.assigns

    case CRM.sync_prospect(tenant, prospect, %{"source" => "operator"}) do
      {:ok, synced} ->
        {:noreply,
         socket
         |> assign(prospect: synced)
         |> put_flash(:info, "Prospect synced to CRM.")
         |> load_history()}

      {:error, {:sync_failed, failed}} ->
        {:noreply,
         socket
         |> assign(prospect: failed)
         |> put_flash(:error, "CRM sync failed.")
         |> load_history()}

      {:error, :not_sql} ->
        {:noreply, put_flash(socket, :error, "Only SQL-ready prospects can be synced.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not sync this prospect.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      {@prospect.full_name || "Prospect"}
      <:subtitle>{@prospect.title} - {@prospect.company_name}</:subtitle>

      <:actions>
        <.button phx-click="rescore" disabled={!@can_manage_prospects}>
          <.icon name="hero-arrow-path" class="size-4" /> Rescore
        </.button>
      </:actions>
    </.header>

    <section class="nerve-panel mb-6 overflow-hidden">
      <div class="grid divide-y divide-zinc-100 lg:grid-cols-4 lg:divide-x lg:divide-y-0">
        <div class="p-4">
          <p class="nerve-kicker">Decision</p>

          <div class="mt-3 flex flex-wrap items-center gap-2">
            <span class={action_level_class(@decision.action_level)}>
              {action_level_label(@decision.action_level)}
            </span>

            <span class={category_class(@priority_entry.category)}>
              {category_label(@priority_entry.category)}
            </span>
          </div>

          <p class="mt-3 text-sm leading-6 text-zinc-700">{@decision.summary}</p>
        </div>

        <div class="p-4">
          <p class="nerve-kicker">Next action</p>
          <p class="mt-3 text-base font-semibold text-zinc-950">{@priority_entry.next_action}</p>
          <p class="mt-2 text-sm leading-6 text-zinc-600">{@priority_entry.reason}</p>
        </div>

        <div class="p-4">
          <p class="nerve-kicker">Gates</p>

          <div class="mt-3 space-y-2">
            <.gate label="Fit" value={fit_gate_value(@prospect)} passed={fit_gate?(@prospect)} />
            <.gate
              label="Warmth"
              value={warmth_gate_value(@prospect)}
              passed={warmth_gate?(@prospect)}
            />
            <.gate
              label="Connection"
              value={if @prospect.connected, do: "accepted", else: "open"}
              passed={@prospect.connected}
            />
          </div>
        </div>

        <div class="p-4">
          <p class="nerve-kicker">Signal footprint</p>

          <dl class="mt-3 grid grid-cols-2 gap-x-4 gap-y-3 text-sm">
            <div>
              <dt class="text-xs font-medium text-zinc-500">Inbound</dt>
              <dd class="mt-1 font-semibold text-zinc-950">{@event_metrics.inbound}</dd>
            </div>

            <div>
              <dt class="text-xs font-medium text-zinc-500">Outbound</dt>
              <dd class="mt-1 font-semibold text-zinc-950">{@event_metrics.outbound}</dd>
            </div>

            <div>
              <dt class="text-xs font-medium text-zinc-500">Drafts</dt>
              <dd class="mt-1 font-semibold text-zinc-950">{@event_metrics.drafts}</dd>
            </div>

            <div>
              <dt class="text-xs font-medium text-zinc-500">CRM</dt>
              <dd class="mt-1 font-semibold text-zinc-950">{crm_sync_label(@prospect)}</dd>
            </div>
          </dl>
        </div>
      </div>
    </section>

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
            <.fact label="CRM ref" value={@prospect.external_crm_ref || "pending"} />
            <.fact
              label="Eligible"
              value={if Scoring.outreach_eligible?(@prospect), do: "yes", else: "no"}
            />
          </div>
        </section>

        <section :if={@pending_draft} class="nerve-panel border-amber-200 bg-amber-50 p-4 text-sm">
          <div class="flex items-center gap-3">
            <span class="flex size-10 items-center justify-center rounded-lg bg-white text-amber-700">
              <.icon name="hero-pencil-square" class="size-5" />
            </span>

            <div>
              <h3 class="text-sm font-semibold text-zinc-950">Pending approval</h3>
              <p class="text-xs text-zinc-600">
                Review the existing {@pending_draft.kind} draft before creating another one.
              </p>
            </div>
          </div>

          <div class="mt-4 space-y-2">
            <.fact label="Kind" value={@pending_draft.kind} />
            <.fact label="Generated" value={@pending_draft.generated_by || "-"} />
            <.fact label="Created" value={format_time(@pending_draft.inserted_at)} />
          </div>

          <div class="mt-4 flex flex-wrap gap-2">
            <.link
              navigate={~p"/approvals/#{@pending_draft.id}"}
              class="inline-flex min-h-9 items-center gap-2 rounded-lg bg-zinc-950 px-3 py-2 text-sm font-semibold text-white shadow-sm hover:bg-zinc-800"
            >
              <.icon name="hero-eye" class="size-4" /> Review draft
            </.link>

            <.link
              navigate={~p"/approvals"}
              class="inline-flex min-h-9 items-center gap-2 rounded-lg border border-amber-200 bg-white px-3 py-2 text-sm font-semibold text-amber-800 shadow-sm hover:bg-amber-100"
            >
              <.icon name="hero-inbox-stack" class="size-4" /> Approval queue
            </.link>
          </div>
        </section>

        <section class="nerve-panel p-4 text-sm">
          <div class="mb-3 flex items-center gap-3">
            <span class={crm_icon_class(@prospect)}>
              <.icon name="hero-briefcase" class="size-5" />
            </span>

            <div>
              <h3 class="text-sm font-semibold text-zinc-900">CRM handoff</h3>
              <p class="text-xs text-zinc-500">{crm_status_label(@prospect)}</p>
            </div>
          </div>

          <div :if={@prospect.status == "sql"} class="space-y-2">
            <.fact label="Status" value="SQL-ready" />
            <.fact label="CRM system" value={humanize(@prospect.crm_system)} />
            <.fact label="Sync" value={crm_sync_label(@prospect)} />
            <.fact label="CRM ref" value={@prospect.external_crm_ref || "Pending sync"} />
            <.fact label="Last sync" value={format_time(@prospect.crm_synced_at)} />
            <.fact :if={@prospect.crm_sync_error} label="Sync issue" value={@prospect.crm_sync_error} />

            <button
              type="button"
              phx-click="sync_crm"
              disabled={!@can_manage_integrations}
              class={[
                "inline-flex w-full min-h-9 items-center justify-center gap-2 rounded-lg px-3 py-2 text-sm font-semibold shadow-sm",
                @can_manage_integrations && "bg-zinc-950 text-white hover:bg-zinc-800",
                !@can_manage_integrations && "cursor-not-allowed bg-zinc-200 text-zinc-500"
              ]}
            >
              <.icon name="hero-cloud-arrow-up" class="size-4" /> {crm_sync_button_label(@prospect)}
            </button>
          </div>

          <form
            :if={@prospect.status != "sql" and @can_manage_prospects}
            id="crm-handoff-form"
            phx-submit="mark_sql_handoff"
            class="space-y-3"
          >
            <div>
              <label class="mb-1 block text-xs font-semibold text-zinc-600">Reason</label>
              <select
                name="reason"
                class="w-full rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm outline-none focus:border-zinc-500 focus:ring-2 focus:ring-zinc-200"
              >
                <option :for={{label, value} <- handoff_reason_options()} value={value}>
                  {label}
                </option>
              </select>
            </div>

            <div>
              <label class="mb-1 block text-xs font-semibold text-zinc-600">CRM</label>
              <select
                name="crm_system"
                class="w-full rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm outline-none focus:border-zinc-500 focus:ring-2 focus:ring-zinc-200"
              >
                <option :for={{label, value} <- crm_system_options()} value={value}>
                  {label}
                </option>
              </select>
            </div>

            <div>
              <label class="mb-1 block text-xs font-semibold text-zinc-600">CRM ref</label>
              <input
                type="text"
                name="external_crm_ref"
                value={@prospect.external_crm_ref || ""}
                class="w-full rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm outline-none focus:border-zinc-500 focus:ring-2 focus:ring-zinc-200"
              />
            </div>

            <button
              type="submit"
              class="inline-flex w-full min-h-9 items-center justify-center gap-2 rounded-lg bg-zinc-950 px-3 py-2 text-sm font-semibold text-white shadow-sm hover:bg-zinc-800"
            >
              <.icon name="hero-check-circle" class="size-4" /> Mark SQL-ready
            </button>
          </form>

          <p
            :if={@prospect.status != "sql" and !@can_manage_prospects}
            class="rounded-lg border border-amber-200 bg-amber-50 px-3 py-2 text-sm font-medium text-amber-800"
          >
            Your role can inspect this prospect, but cannot mark CRM handoff.
          </p>
        </section>

        <section class="nerve-panel p-4 text-sm">
          <div class="mb-3 flex flex-wrap items-center gap-2">
            <span class={action_level_class(@decision.action_level)}>
              {action_level_label(@decision.action_level)}
            </span>

            <h3 class="text-sm font-semibold text-zinc-900">Decision brief</h3>
          </div>

          <p class="leading-6 text-zinc-700">{@decision.summary}</p>

          <div class="mt-3 space-y-3">
            <div>
              <p class="mb-2 text-xs font-semibold uppercase text-zinc-500">
                Fit signals
              </p>

              <div class="flex flex-wrap gap-1">
                <.signal :for={reason <- @decision.fit_reasons} text={reason} />
              </div>
            </div>

            <div>
              <p class="mb-2 text-xs font-semibold uppercase text-zinc-500">
                Warmth signals
              </p>

              <div class="flex flex-wrap gap-1">
                <.signal :for={reason <- @decision.warmth_reasons} text={reason} />
              </div>
            </div>

            <div :if={!Enum.empty?(@decision.risk_flags)}>
              <p class="mb-2 text-xs font-semibold uppercase text-rose-700">
                Risks
              </p>

              <div class="flex flex-wrap gap-1">
                <.signal
                  :for={risk <- @decision.risk_flags}
                  text={risk}
                  class="bg-rose-50 text-rose-700 ring-rose-200"
                />
              </div>
            </div>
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

        <.button
          phx-click="draft_message"
          class="w-full"
          disabled={!@can_manage_prospects or not is_nil(@pending_draft)}
        >
          <.icon name="hero-envelope" class="size-4" /> Draft outreach message
        </.button>

        <.form
          for={@comment_form}
          id="draft-comment-form"
          phx-submit="draft_comment"
          class="nerve-panel space-y-3 p-4"
        >
          <.input
            field={@comment_form[:post_content]}
            type="textarea"
            label="Post content (comment context - post only)"
            rows="3"
          /> <.input field={@comment_form[:post_url]} type="text" label="Post URL (optional)" />
          <.button
            type="submit"
            class="w-full"
            disabled={!@can_manage_prospects or not is_nil(@pending_draft)}
          >
            <.icon name="hero-chat-bubble-left" class="size-4" /> Draft comment
          </.button>
        </.form>

        <.form
          for={@reply_form}
          id="record-reply-form"
          phx-submit="record_reply"
          class="nerve-panel space-y-3 p-4"
        >
          <.input
            field={@reply_form[:reply]}
            type="textarea"
            label="Record an inbound reply"
            rows="2"
          />
          <.button type="submit" class="w-full" disabled={!@can_manage_prospects}>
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
          <div class="mb-2 flex flex-wrap items-center justify-between gap-2">
            <h3 class="text-sm font-semibold text-zinc-700">
              Event timeline (Plane B - append-only)
            </h3>

            <span class="text-xs font-medium text-zinc-500">
              {@event_metrics.total} total events
            </span>
          </div>

          <div
            :if={Enum.empty?(@event_timeline)}
            class="rounded-lg border border-dashed border-zinc-300 bg-white px-4 py-3 text-sm text-zinc-500"
          >
            No prospect events yet.
          </div>

          <div :if={!Enum.empty?(@event_timeline)} class="nerve-panel divide-y divide-zinc-100">
            <div :for={item <- @event_timeline} class="px-4 py-4">
              <div class="flex gap-3">
                <span class={timeline_icon_class(item.tone)}>
                  <.icon name={item.icon} class="size-4" />
                </span>

                <div class="min-w-0 flex-1">
                  <div class="flex flex-wrap items-center justify-between gap-x-4 gap-y-1">
                    <span class="text-sm font-semibold text-zinc-950">{item.label}</span>
                    <span class="text-xs text-zinc-500">{format_time(item.event.occurred_at)}</span>
                  </div>

                  <p class="mt-1 text-sm leading-6 text-zinc-600">{item.summary}</p>

                  <div :if={!Enum.empty?(item.details)} class="mt-2 flex flex-wrap gap-1">
                    <.signal :for={detail <- item.details} text={detail} />
                  </div>

                  <div class="mt-2 flex flex-wrap gap-x-4 gap-y-1 text-xs text-zinc-500">
                    <span :if={item.event.fit_score}>Fit snapshot: {item.event.fit_score}</span>
                    <span :if={item.event.warmth_score}>
                      Warmth snapshot: {item.event.warmth_score}
                    </span>
                  </div>
                </div>
              </div>
            </div>
          </div>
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

  attr :text, :string, required: true
  attr :class, :string, default: "bg-zinc-50 text-zinc-600 ring-zinc-200"

  defp signal(assigns) do
    ~H"""
    <span class={["inline-flex rounded-md px-2 py-1 text-xs font-medium ring-1", @class]}>
      {@text}
    </span>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :passed, :boolean, required: true

  defp gate(assigns) do
    ~H"""
    <div class="flex items-center justify-between gap-3 text-sm">
      <span class="text-zinc-500">{@label}</span>
      <span class={[
        "inline-flex items-center gap-1 rounded-md px-2 py-1 text-xs font-semibold ring-1",
        @passed && "bg-emerald-50 text-emerald-700 ring-emerald-200",
        !@passed && "bg-amber-50 text-amber-800 ring-amber-200"
      ]}>
        <.icon name={if @passed, do: "hero-check", else: "hero-clock"} class="size-3.5" />
        {@value}
      </span>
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

  @inbound_events ~w(connection_accepted profile_view_received comment_received_reply message_replied)
  @outbound_events ~w(followed post_liked comment_posted connection_sent message_sent)
  @draft_events ~w(comment_drafted comment_approved)
  @crm_events ~w(sql_handoff crm_sync_succeeded crm_sync_failed)

  defp event_metrics(history) do
    %{
      total: length(history),
      inbound: count_events(history, @inbound_events),
      outbound: count_events(history, @outbound_events),
      drafts: count_events(history, @draft_events),
      crm: count_events(history, @crm_events)
    }
  end

  defp count_events(history, event_types) do
    Enum.count(history, &(&1.event_type in event_types))
  end

  defp event_timeline(history) do
    history
    |> Enum.take(16)
    |> Enum.map(fn event ->
      %{
        event: event,
        label: event_label(event.event_type),
        summary: event_summary(event),
        details: event_details(event.payload || %{}),
        tone: event_tone(event.event_type),
        icon: event_icon(event.event_type)
      }
    end)
  end

  defp event_label(event_type), do: humanize(event_type)

  defp event_summary(%{event_type: "suspect_imported", payload: payload}) do
    source = humanize(payload["source"])
    reason = humanize(payload["discovery_reason"])
    "Imported from #{source}; reason: #{reason}."
  end

  defp event_summary(%{event_type: "fit_scored"}), do: "Fit score snapshot saved."

  defp event_summary(%{event_type: "warmth_threshold_crossed"}),
    do: "Warmth crossed the outreach timing threshold."

  defp event_summary(%{event_type: "connection_sent"}), do: "Connection request sent."

  defp event_summary(%{event_type: "connection_accepted"}),
    do: "Connection accepted; outreach gate improved."

  defp event_summary(%{event_type: "comment_drafted"}), do: "Comment draft created for review."
  defp event_summary(%{event_type: "comment_approved"}), do: "Comment approved by an operator."
  defp event_summary(%{event_type: "comment_posted"}), do: "Comment marked as posted."
  defp event_summary(%{event_type: "message_sent"}), do: "Message marked as sent."
  defp event_summary(%{event_type: "message_replied"}), do: "Inbound reply recorded."

  defp event_summary(%{event_type: "reply_classified", payload: payload}) do
    "Reply classified as #{humanize(payload["classification"])}."
  end

  defp event_summary(%{event_type: "sql_handoff"}),
    do: "sql handoff recorded; prospect is ready for CRM."

  defp event_summary(%{event_type: "crm_sync_succeeded"}), do: "CRM sync completed."
  defp event_summary(%{event_type: "crm_sync_failed"}), do: "CRM sync failed and needs review."

  defp event_summary(%{event_type: "workflow_started"}), do: "Workflow started from the queue."
  defp event_summary(%{event_type: "workflow_paused"}), do: "Workflow paused by an operator."
  defp event_summary(%{event_type: "workflow_resumed"}), do: "Workflow resumed by an operator."
  defp event_summary(%{event_type: "workflow_frozen"}), do: "Workflow frozen."
  defp event_summary(%{event_type: event_type}), do: "#{humanize(event_type)} recorded."

  defp event_details(payload) when is_map(payload) do
    payload
    |> Enum.reject(fn {_key, value} -> is_nil(value) or value == "" end)
    |> Enum.take(5)
    |> Enum.map(fn {key, value} -> "#{humanize(key)}: #{humanize_value(value)}" end)
  end

  defp event_details(_payload), do: []

  defp event_tone("crm_sync_failed"), do: :rose
  defp event_tone("workflow_frozen"), do: :rose
  defp event_tone(event_type) when event_type in @inbound_events, do: :emerald
  defp event_tone(event_type) when event_type in @outbound_events, do: :blue
  defp event_tone(event_type) when event_type in @draft_events, do: :amber
  defp event_tone(event_type) when event_type in @crm_events, do: :violet
  defp event_tone(_event_type), do: :zinc

  defp event_icon(event_type) when event_type in @inbound_events, do: "hero-arrow-down-left"
  defp event_icon(event_type) when event_type in @outbound_events, do: "hero-arrow-up-right"
  defp event_icon(event_type) when event_type in @draft_events, do: "hero-pencil-square"
  defp event_icon(event_type) when event_type in @crm_events, do: "hero-briefcase"
  defp event_icon("fit_scored"), do: "hero-chart-bar"
  defp event_icon("warmth_threshold_crossed"), do: "hero-fire"
  defp event_icon(event_type) when event_type in @workflow_event_types, do: "hero-cog-6-tooth"
  defp event_icon(_event_type), do: "hero-sparkles"

  defp latest_payload(history, event_type) do
    case Enum.find(history, &(&1.event_type == event_type)) do
      nil -> nil
      event -> event.payload || %{}
    end
  end

  defp yes_no(true), do: "yes"
  defp yes_no(false), do: "no"
  defp yes_no(value), do: value

  defp handoff_reason_options do
    [
      {"Buying intent", "buying_intent"},
      {"Budget and timing", "budget_timing"},
      {"Decision-maker fit", "decision_maker_fit"},
      {"Manual qualification", "manual_qualification"}
    ]
  end

  defp crm_system_options do
    [
      {"HubSpot", "hubspot"},
      {"Salesforce", "salesforce"},
      {"Pipedrive", "pipedrive"},
      {"Other", "other"}
    ]
  end

  defp crm_status_label(%{status: "sql"}), do: "Ready for CRM sync"
  defp crm_status_label(_prospect), do: "Not handed off yet"

  defp crm_sync_label(%{crm_sync_status: "synced"}), do: "Synced"
  defp crm_sync_label(%{crm_sync_status: "failed"}), do: "Failed"
  defp crm_sync_label(%{crm_sync_status: "pending"}), do: "Ready to sync"
  defp crm_sync_label(_prospect), do: "Not ready"

  defp crm_sync_button_label(%{crm_sync_status: "failed"}), do: "Retry CRM sync"
  defp crm_sync_button_label(%{crm_sync_status: "synced"}), do: "Sync again"
  defp crm_sync_button_label(_prospect), do: "Sync to CRM"

  defp crm_icon_class(%{status: "sql"}),
    do: "flex size-10 items-center justify-center rounded-lg bg-emerald-50 text-emerald-700"

  defp crm_icon_class(_prospect),
    do: "flex size-10 items-center justify-center rounded-lg bg-zinc-100 text-zinc-500"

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
      "inline-flex rounded-md bg-rose-50 px-2 py-1 text-xs font-semibold text-rose-700 ring-1 ring-rose-200"

  defp fit_gate?(prospect), do: (prospect.fit_score || 0) >= 50 and prospect.fit_band != "discard"
  defp warmth_gate?(prospect), do: (prospect.warmth_score || 0) >= 40

  defp fit_gate_value(prospect) do
    "#{prospect.fit_score || 0}/50 #{band(prospect.fit_band)}"
  end

  defp warmth_gate_value(prospect), do: "#{prospect.warmth_score || 0}/40"

  defp authorize(socket, permission) do
    if Accounts.can?(socket.assigns.current_user, permission),
      do: :ok,
      else: {:error, :unauthorized}
  end

  defp unauthorized(socket),
    do: put_flash(socket, :error, "You do not have permission for this action.")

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

  defp humanize(value), do: value |> to_string() |> humanize()

  defp humanize_value(true), do: "yes"
  defp humanize_value(false), do: "no"
  defp humanize_value(value) when is_binary(value), do: humanize(value)
  defp humanize_value(value), do: to_string(value)

  defp timeline_icon_class(:emerald),
    do:
      "flex size-9 shrink-0 items-center justify-center rounded-lg bg-emerald-50 text-emerald-700"

  defp timeline_icon_class(:blue),
    do: "flex size-9 shrink-0 items-center justify-center rounded-lg bg-blue-50 text-blue-700"

  defp timeline_icon_class(:amber),
    do: "flex size-9 shrink-0 items-center justify-center rounded-lg bg-amber-50 text-amber-700"

  defp timeline_icon_class(:violet),
    do: "flex size-9 shrink-0 items-center justify-center rounded-lg bg-violet-50 text-violet-700"

  defp timeline_icon_class(:rose),
    do: "flex size-9 shrink-0 items-center justify-center rounded-lg bg-rose-50 text-rose-700"

  defp timeline_icon_class(_tone),
    do: "flex size-9 shrink-0 items-center justify-center rounded-lg bg-zinc-100 text-zinc-600"

  defp format_time(nil), do: "-"
  defp format_time(%DateTime{} = datetime), do: Calendar.strftime(datetime, "%b %d %H:%M")

  defp band(nil), do: ""
  defp band(value), do: "(#{value})"
end
