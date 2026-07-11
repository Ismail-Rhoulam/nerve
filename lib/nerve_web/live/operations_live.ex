defmodule NerveWeb.OperationsLive do
  @moduledoc "Read-only operations center for pilot health and blockers."
  use NerveWeb, :live_view

  alias Nerve.{Accounts, CRM, Operations, Prospects}

  @blocker_filters ~w(all approval workflow crm quota)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Operations")
     |> assign(blocker_filter: "all")
     |> assign(
       :can_manage_integrations,
       Accounts.can?(socket.assigns.current_user, :manage_integrations)
     )
     |> load_snapshot()}
  end

  @impl true
  def handle_event("refresh", _params, socket) do
    {:noreply, load_snapshot(socket)}
  end

  def handle_event("filter_blockers", %{"kind" => kind}, socket) do
    {:noreply,
     socket
     |> assign(:blocker_filter, valid_filter(kind))
     |> assign_visible_blockers()}
  end

  def handle_event("sync_crm", %{"id" => id}, socket) do
    with :ok <- authorize(socket, :manage_integrations) do
      sync_crm(id, socket)
    else
      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "You do not have permission to sync CRM.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Operations
      <:subtitle>
        Daily pilot health across approvals, workflows, LinkedIn quotas, and CRM handoff.
      </:subtitle>

      <:actions>
        <button
          type="button"
          phx-click="refresh"
          class="inline-flex min-h-9 items-center justify-center gap-2 rounded-lg bg-zinc-950 px-3 py-2 text-sm font-semibold text-white shadow-sm hover:bg-zinc-800"
        >
          <.icon name="hero-arrow-path" class="size-4" /> Refresh
        </button>
      </:actions>
    </.header>

    <section class="mb-5 grid gap-4 lg:grid-cols-[1.2fr_1fr_1fr_1fr]">
      <div class={["nerve-panel p-5", health_border(@snapshot.health)]}>
        <p class="nerve-kicker">Pilot health</p>

        <div class="mt-3 flex items-center gap-3">
          <span class={[
            "flex size-11 items-center justify-center rounded-lg",
            health_icon_bg(@snapshot.health)
          ]}>
            <.icon name={health_icon(@snapshot.health)} class="size-5" />
          </span>

          <div>
            <p class="text-xl font-semibold text-zinc-950">{@snapshot.health_label}</p>
            <p class="text-sm text-zinc-600">
              {@snapshot.blocker_count} blockers, {@snapshot.pending_reviews_count} reviews waiting.
            </p>
          </div>
        </div>
      </div>

      <.metric_card
        label="Pending approvals"
        value={@snapshot.pending_reviews_count}
        detail="Human review gate"
        icon="hero-check-badge"
        tone={if @snapshot.pending_reviews_count > 0, do: "amber", else: "emerald"}
      />

      <.metric_card
        label="Workflow queue"
        value={@snapshot.action_queue_count}
        detail={"#{@snapshot.workflow_counts.running} running, #{@snapshot.workflow_counts.paused} paused"}
        icon="hero-queue-list"
        tone={if @snapshot.workflow_counts.paused > 0, do: "amber", else: "blue"}
      />

      <.metric_card
        label="CRM sync queue"
        value={@snapshot.crm_queue_count}
        detail={"#{@snapshot.crm_pending_count} pending, #{@snapshot.crm_failed_count} failed"}
        icon="hero-arrow-path-rounded-square"
        tone={if @snapshot.crm_failed_count > 0, do: "rose", else: "blue"}
      />
    </section>

    <section class="mb-5 grid gap-4 xl:grid-cols-[1.15fr_0.85fr]">
      <div class="nerve-panel p-5">
        <div class="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
          <div>
            <p class="nerve-kicker">Attention queue</p>
            <h2 class="mt-1 text-lg font-semibold text-zinc-950">What needs an operator next</h2>
            <p class="mt-1 text-sm text-zinc-600">
              Blockers are derived from durable workflow, approval, quota, and CRM state.
            </p>
          </div>

          <.pill tone={if @snapshot.blocker_count > 0, do: "amber", else: "emerald"}>
            {length(@visible_blockers)} shown / {@snapshot.blocker_count} open
          </.pill>
        </div>

        <div
          :if={@snapshot.blocker_count > 0}
          class="mt-4 flex flex-wrap gap-2"
          role="group"
          aria-label="Filter blockers"
        >
          <button
            :for={filter <- blocker_filters()}
            type="button"
            phx-click="filter_blockers"
            phx-value-kind={filter}
            class={[
              "inline-flex min-h-8 items-center justify-center gap-2 rounded-lg border px-3 py-1.5 text-sm font-semibold",
              filter == @blocker_filter && "border-zinc-950 bg-zinc-950 text-white",
              filter != @blocker_filter && "border-zinc-200 bg-white text-zinc-700 hover:bg-zinc-50"
            ]}
          >
            {filter_label(filter)}
            <span class={[
              "rounded-full px-2 py-0.5 text-xs",
              filter == @blocker_filter && "bg-white/15 text-white",
              filter != @blocker_filter && "bg-zinc-100 text-zinc-600"
            ]}>
              {filter_count(@snapshot.blockers, filter)}
            </span>
          </button>
        </div>

        <div
          :if={Enum.empty?(@visible_blockers)}
          class="mt-4 rounded-lg border border-dashed border-zinc-200 p-4 text-sm text-zinc-500"
        >
          No blockers in this view.
        </div>

        <div :if={!Enum.empty?(@visible_blockers)} class="mt-4 divide-y divide-zinc-100">
          <div :for={blocker <- Enum.take(@visible_blockers, 8)} class="py-4 first:pt-0 last:pb-0">
            <div class="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
              <div class="min-w-0">
                <div class="flex flex-wrap items-center gap-2">
                  <.pill tone={blocker_tone(blocker.tone)}>{humanize(blocker.kind)}</.pill>
                  <span class="font-semibold text-zinc-950">{blocker.title}</span>
                </div>

                <p class="mt-1 text-sm text-zinc-600">{blocker.detail}</p>

                <p :if={blocker.prospect} class="mt-2 text-sm text-zinc-700">
                  <span class="font-semibold">{prospect_name(blocker.prospect)}</span>
                  <span class="text-zinc-500">
                    - {blocker.prospect.title || "Role unknown"} at {blocker.prospect.company_name ||
                      "Unknown company"}
                  </span>
                </p>
              </div>

              <div class="flex flex-wrap gap-2">
                <button
                  :if={blocker.kind == :crm && blocker.prospect}
                  type="button"
                  phx-click="sync_crm"
                  phx-value-id={blocker.prospect.id}
                  disabled={!@can_manage_integrations}
                  class={[
                    "inline-flex min-h-9 items-center justify-center gap-2 rounded-lg px-3 py-2 text-sm font-semibold shadow-sm",
                    @can_manage_integrations && "bg-zinc-950 text-white hover:bg-zinc-800",
                    !@can_manage_integrations && "cursor-not-allowed bg-zinc-200 text-zinc-500"
                  ]}
                >
                  <.icon name="hero-arrow-path" class="size-4" /> Retry CRM
                </button>

                <.link
                  navigate={blocker.path}
                  class="inline-flex min-h-9 items-center justify-center gap-2 rounded-lg border border-zinc-200 px-3 py-2 text-sm font-semibold text-zinc-800 shadow-sm hover:bg-zinc-50"
                >
                  {blocker.action_label}
                </.link>
              </div>
            </div>
          </div>
        </div>
      </div>

      <div class="nerve-panel p-5">
        <p class="nerve-kicker">LinkedIn quota guardrails</p>
        <h2 class="mt-1 text-lg font-semibold text-zinc-950">{@snapshot.quota.status_label}</h2>

        <div class="mt-4 space-y-4">
          <.quota_meter
            label="Daily actions"
            used={@snapshot.quota.daily_used}
            cap={@snapshot.quota.daily_cap}
            remaining={@snapshot.quota.daily_remaining}
            percent={@snapshot.quota.daily_percent}
          />

          <.quota_meter
            label="Weekly connections"
            used={@snapshot.quota.weekly_connection_used}
            cap={@snapshot.quota.weekly_connection_cap}
            remaining={@snapshot.quota.weekly_connection_remaining}
            percent={@snapshot.quota.weekly_connection_percent}
          />
        </div>

        <div :if={@snapshot.quota.warnings != []} class="mt-4 space-y-2">
          <p
            :for={warning <- @snapshot.quota.warnings}
            class="rounded-lg bg-amber-50 px-3 py-2 text-sm text-amber-900"
          >
            {warning}
          </p>
        </div>
      </div>
    </section>

    <section class="mb-5 grid gap-4 xl:grid-cols-[0.85fr_1.15fr]">
      <div class="nerve-panel p-5">
        <p class="nerve-kicker">Workflow mix</p>
        <h2 class="mt-1 text-lg font-semibold text-zinc-950">Active prospect automation state</h2>

        <div class="mt-4 grid grid-cols-2 gap-3">
          <.workflow_fact label="Not started" value={@snapshot.workflow_counts.not_started} />
          <.workflow_fact label="Running" value={@snapshot.workflow_counts.running} />
          <.workflow_fact label="Paused" value={@snapshot.workflow_counts.paused} />
          <.workflow_fact label="Done" value={@snapshot.workflow_counts.done} />
        </div>
      </div>

      <div class="nerve-panel p-5">
        <div class="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
          <div>
            <p class="nerve-kicker">CRM sync health</p>
            <h2 class="mt-1 text-lg font-semibold text-zinc-950">
              {@snapshot.crm_queue_count} prospects waiting for CRM handoff
            </h2>
          </div>

          <.link
            navigate={~p"/integrations"}
            class="inline-flex min-h-9 items-center justify-center gap-2 rounded-lg border border-zinc-200 px-3 py-2 text-sm font-semibold text-zinc-800 shadow-sm hover:bg-zinc-50"
          >
            Open integrations
          </.link>
        </div>

        <div
          :if={Enum.empty?(@snapshot.crm_queue)}
          class="mt-4 rounded-lg border border-dashed border-zinc-200 p-4 text-sm text-zinc-500"
        >
          No CRM sync work waiting.
        </div>

        <div :if={!Enum.empty?(@snapshot.crm_queue)} class="mt-4">
          <.table
            id="operations-crm-queue"
            rows={Enum.take(@snapshot.crm_queue, 6)}
            row_id={fn p -> "ops-crm-#{p.id}" end}
          >
            <:col :let={p} label="Prospect">
              <.link
                navigate={~p"/prospects/#{p.id}"}
                class="font-semibold text-zinc-950 hover:underline"
              >
                {prospect_name(p)}
              </.link>
              <div class="text-xs text-zinc-500">{p.company_name || "-"}</div>
            </:col>

            <:col :let={p} label="Status">
              <.pill tone={sync_tone(p.crm_sync_status)}>{sync_label(p.crm_sync_status)}</.pill>
            </:col>

            <:col :let={p} label="Issue">
              <span class="max-w-60 truncate text-zinc-600">{p.crm_sync_error || "-"}</span>
            </:col>

            <:col :let={p} label="Action">
              <button
                type="button"
                phx-click="sync_crm"
                phx-value-id={p.id}
                disabled={!@can_manage_integrations}
                class={[
                  "inline-flex min-h-9 items-center justify-center gap-2 rounded-lg px-3 py-2 text-sm font-semibold shadow-sm",
                  @can_manage_integrations && "bg-zinc-950 text-white hover:bg-zinc-800",
                  !@can_manage_integrations && "cursor-not-allowed bg-zinc-200 text-zinc-500"
                ]}
              >
                <.icon name={sync_button_icon(p.crm_sync_status)} class="size-4" />
                {sync_button_label(p.crm_sync_status)}
              </button>
            </:col>
          </.table>
        </div>
      </div>
    </section>

    <section class="nerve-panel p-5">
      <div class="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
        <div>
          <p class="nerve-kicker">Recent CRM activity</p>
          <h2 class="mt-1 text-lg font-semibold text-zinc-950">Latest sync attempts</h2>
        </div>

        <.pill tone="blue">{length(@snapshot.crm_activity)} visible</.pill>
      </div>

      <div
        :if={Enum.empty?(@snapshot.crm_activity)}
        class="mt-4 rounded-lg border border-dashed border-zinc-200 p-4 text-sm text-zinc-500"
      >
        No CRM sync attempts yet.
      </div>

      <div :if={!Enum.empty?(@snapshot.crm_activity)} class="mt-4">
        <.table
          id="operations-crm-activity"
          rows={@snapshot.crm_activity}
          row_id={fn row -> "ops-crm-activity-#{row.event.event_id}" end}
        >
          <:col :let={row} label="Prospect">
            <.link
              navigate={~p"/prospects/#{row.prospect.id}"}
              class="font-semibold text-zinc-950 hover:underline"
            >
              {prospect_name(row.prospect)}
            </.link>
          </:col>

          <:col :let={row} label="Result">
            <.pill tone={activity_tone(row.result)}>{humanize(row.result)}</.pill>
          </:col>

          <:col :let={row} label="Attempt">
            <span class="font-semibold text-zinc-950">Attempt {row.attempt}</span>
          </:col>

          <:col :let={row} label="Issue">
            <span class="max-w-60 truncate text-zinc-600">{activity_issue(row)}</span>
          </:col>

          <:col :let={row} label="When">
            <span class="text-zinc-600">{format_time(row.event.occurred_at)}</span>
          </:col>
        </.table>
      </div>
    </section>
    """
  end

  defp load_snapshot(socket) do
    socket
    |> assign(:snapshot, Operations.snapshot(socket.assigns.current_tenant))
    |> assign_visible_blockers()
  end

  defp assign_visible_blockers(socket) do
    assign(
      socket,
      :visible_blockers,
      filtered_blockers(socket.assigns.snapshot.blockers, socket.assigns.blocker_filter)
    )
  end

  defp sync_crm(id, socket) do
    tenant = socket.assigns.current_tenant
    prospect = Prospects.get!(tenant, id)

    case CRM.sync_prospect(tenant, prospect, %{"source" => "operations"}) do
      {:ok, synced} ->
        {:noreply,
         socket
         |> put_flash(:info, "Synced #{synced.full_name || "prospect"} to CRM.")
         |> load_snapshot()}

      {:error, {:sync_failed, failed}} ->
        {:noreply,
         socket
         |> put_flash(:error, "CRM sync failed for #{failed.full_name || "prospect"}.")
         |> load_snapshot()}

      {:error, :not_sql} ->
        {:noreply, put_flash(socket, :error, "Only SQL-ready prospects can be synced.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not sync this prospect.")}
    end
  end

  defp authorize(socket, permission) do
    if Accounts.can?(socket.assigns.current_user, permission),
      do: :ok,
      else: {:error, :unauthorized}
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :detail, :string, required: true
  attr :icon, :string, required: true
  attr :tone, :string, required: true

  defp metric_card(assigns) do
    ~H"""
    <div class="nerve-panel p-5">
      <div class="flex items-start justify-between gap-3">
        <div>
          <p class="nerve-kicker">{@label}</p>
          <p class="mt-2 text-3xl font-semibold text-zinc-950">{@value}</p>
          <p class="mt-1 text-sm text-zinc-600">{@detail}</p>
        </div>

        <span class={["flex size-11 items-center justify-center rounded-lg", metric_icon_bg(@tone)]}>
          <.icon name={@icon} class="size-5" />
        </span>
      </div>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :used, :integer, required: true
  attr :cap, :integer, required: true
  attr :remaining, :integer, required: true
  attr :percent, :integer, required: true

  defp quota_meter(assigns) do
    ~H"""
    <div>
      <div class="flex items-center justify-between gap-3 text-sm">
        <span class="font-semibold text-zinc-800">{@label}</span>
        <span class="text-zinc-500">{@remaining} left</span>
      </div>

      <div class="mt-2 h-2 overflow-hidden rounded-full bg-zinc-100">
        <div class="h-full rounded-full bg-zinc-950" style={"width: #{@percent}%"} />
      </div>

      <p class="mt-1 text-xs text-zinc-500">{@used} used of {@cap}</p>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :integer, required: true

  defp workflow_fact(assigns) do
    ~H"""
    <div class="rounded-lg border border-zinc-200 bg-zinc-50 p-3">
      <p class="text-2xl font-semibold text-zinc-950">{@value}</p>
      <p class="mt-1 text-xs font-medium text-zinc-500">{@label}</p>
    </div>
    """
  end

  attr :tone, :string, default: "zinc"
  slot :inner_block, required: true

  defp pill(assigns) do
    ~H"""
    <span class={[
      "inline-flex items-center rounded-full px-2.5 py-1 text-xs font-semibold",
      pill_class(@tone)
    ]}>
      {render_slot(@inner_block)}
    </span>
    """
  end

  defp health_border(:blocked), do: "border-rose-300 bg-rose-50"
  defp health_border(:watch), do: "border-amber-300 bg-amber-50"
  defp health_border(:healthy), do: "border-emerald-300 bg-emerald-50"

  defp health_icon(:blocked), do: "hero-no-symbol"
  defp health_icon(:watch), do: "hero-exclamation-triangle"
  defp health_icon(:healthy), do: "hero-shield-check"

  defp health_icon_bg(:blocked), do: "bg-rose-100 text-rose-700"
  defp health_icon_bg(:watch), do: "bg-amber-100 text-amber-700"
  defp health_icon_bg(:healthy), do: "bg-emerald-100 text-emerald-700"

  defp metric_icon_bg("amber"), do: "bg-amber-50 text-amber-700"
  defp metric_icon_bg("blue"), do: "bg-sky-50 text-sky-700"
  defp metric_icon_bg("emerald"), do: "bg-emerald-50 text-emerald-700"
  defp metric_icon_bg("rose"), do: "bg-rose-50 text-rose-700"

  defp blocker_tone(:danger), do: "rose"
  defp blocker_tone(:warning), do: "amber"
  defp blocker_tone(_tone), do: "zinc"

  defp sync_tone("failed"), do: "rose"
  defp sync_tone("pending"), do: "amber"
  defp sync_tone("synced"), do: "emerald"
  defp sync_tone(_status), do: "zinc"

  defp activity_tone("synced"), do: "emerald"
  defp activity_tone("success"), do: "emerald"
  defp activity_tone("failed"), do: "rose"
  defp activity_tone(_result), do: "zinc"

  defp pill_class("amber"), do: "bg-amber-50 text-amber-800"
  defp pill_class("blue"), do: "bg-sky-50 text-sky-800"
  defp pill_class("emerald"), do: "bg-emerald-50 text-emerald-800"
  defp pill_class("rose"), do: "bg-rose-50 text-rose-800"
  defp pill_class(_tone), do: "bg-zinc-100 text-zinc-700"

  defp prospect_name(prospect), do: prospect.full_name || "Prospect"

  defp sync_label(nil), do: "Not started"
  defp sync_label(status), do: humanize(status)

  defp activity_issue(%{failure_kind: kind}) when kind not in [nil, "none"], do: humanize(kind)
  defp activity_issue(_row), do: "-"

  defp blocker_filters, do: @blocker_filters

  defp valid_filter(filter) when filter in @blocker_filters, do: filter
  defp valid_filter(_filter), do: "all"

  defp filtered_blockers(blockers, "all"), do: blockers

  defp filtered_blockers(blockers, filter) do
    Enum.filter(blockers, &(Atom.to_string(&1.kind) == filter))
  end

  defp filter_count(blockers, "all"), do: length(blockers)
  defp filter_count(blockers, filter), do: length(filtered_blockers(blockers, filter))

  defp filter_label("all"), do: "All"
  defp filter_label("approval"), do: "Approvals"
  defp filter_label("workflow"), do: "Workflows"
  defp filter_label("crm"), do: "CRM"
  defp filter_label("quota"), do: "Quota"

  defp sync_button_label("failed"), do: "Retry"
  defp sync_button_label("synced"), do: "Sync again"
  defp sync_button_label(_status), do: "Sync now"

  defp sync_button_icon("pending"), do: "hero-cloud-arrow-up"
  defp sync_button_icon(_status), do: "hero-arrow-path"

  defp humanize(nil), do: "-"
  defp humanize(value) when is_atom(value), do: value |> Atom.to_string() |> humanize()

  defp humanize(value) when is_binary(value) do
    value
    |> String.replace("_", " ")
    |> String.capitalize()
  end

  defp format_time(%DateTime{} = dt), do: Calendar.strftime(dt, "%b %d %H:%M UTC")
  defp format_time(_), do: "-"
end
