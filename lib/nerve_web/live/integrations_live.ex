defmodule NerveWeb.IntegrationsLive do
  @moduledoc "CRM handoff and LinkedIn quota visibility for the current workspace."
  use NerveWeb, :live_view

  alias Nerve.{Accounts, CRM, Prospects, Scheduler}

  @impl true
  def mount(_params, _session, socket) do
    tenant = socket.assigns.current_tenant

    {:ok,
     socket
     |> assign(page_title: "Integrations")
     |> assign(
       :can_manage_integrations,
       Accounts.can?(socket.assigns.current_user, :manage_integrations)
     )
     |> assign(:crm_connection_test, nil)
     |> assign(:quota, Scheduler.quota_snapshot(tenant.id))
     |> load_crm_queue()}
  end

  @impl true
  def handle_event("save_crm_configuration", %{"crm" => attrs}, socket) do
    with :ok <- authorize(socket, :manage_integrations) do
      save_crm_configuration(attrs, socket)
    else
      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "You do not have permission to update CRM.")}
    end
  end

  @impl true
  def handle_event("test_crm_connection", _params, socket) do
    with :ok <- authorize(socket, :manage_integrations) do
      test_crm_connection(socket)
    else
      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "You do not have permission to test CRM.")}
    end
  end

  @impl true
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
      Integrations
      <:subtitle>CRM handoff readiness and LinkedIn action limits for this workspace.</:subtitle>
    </.header>

    <section class="nerve-panel mb-5 p-4">
      <div class="flex flex-col gap-4 lg:flex-row lg:items-start lg:justify-between">
        <div>
          <p class="nerve-kicker">CRM configuration</p>
          <h2 class="mt-1 text-lg font-semibold text-zinc-950">
            {humanize_label(@crm_config.provider)} connector
          </h2>
          <p class="mt-1 text-sm text-zinc-600">
            Adapter {@crm_config.adapter_name} - {humanize_label(@crm_config.mode)} mode - {source_label(
              @crm_config.source
            )}
          </p>
        </div>

        <button
          type="button"
          phx-click="test_crm_connection"
          disabled={!@can_manage_integrations}
          class={[
            "inline-flex min-h-9 items-center justify-center gap-2 rounded-lg px-3 py-2 text-sm font-semibold shadow-sm",
            @can_manage_integrations && "bg-zinc-950 text-white hover:bg-zinc-800",
            !@can_manage_integrations && "cursor-not-allowed bg-zinc-200 text-zinc-500"
          ]}
        >
          <.icon name="hero-signal" class="size-4" /> Test connection
        </button>
      </div>

      <div class="mt-4 grid gap-4 border-y border-zinc-100 py-4 md:grid-cols-5">
        <div>
          <p class="nerve-kicker">Source</p>
          <.pill tone={source_tone(@crm_config.source)}>
            {source_label(@crm_config.source)}
          </.pill>
        </div>

        <div>
          <p class="nerve-kicker">Credentials</p>
          <.pill tone={credential_tone(@crm_config.credential_status)}>
            {credential_label(@crm_config.credential_status)}
          </.pill>
        </div>

        <div>
          <p class="nerve-kicker">Endpoint</p>
          <p class="mt-2 truncate text-sm font-medium text-zinc-800">
            {config_value(@crm_config.api_base)}
          </p>
        </div>

        <div>
          <p class="nerve-kicker">Readiness</p>
          <.pill tone={readiness_tone(@crm_config)}>
            {readiness_label(@crm_config)}
          </.pill>
        </div>

        <div>
          <p class="nerve-kicker">Last test</p>
          <.pill tone={connection_test_tone(@crm_connection_test)}>
            {connection_test_label(@crm_connection_test)}
          </.pill>
        </div>
      </div>

      <form
        id="crm-configuration-form"
        phx-submit="save_crm_configuration"
        class="mt-4 grid gap-4 border-t border-zinc-100 pt-4 lg:grid-cols-[1fr_1.5fr_1.5fr_auto]"
      >
        <div>
          <label for="crm-provider" class="block text-sm font-medium text-zinc-700">Provider</label>
          <select
            id="crm-provider"
            name="crm[provider]"
            disabled={!@can_manage_integrations}
            class="mt-1 block w-full rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm outline-none focus:border-zinc-500 focus:ring-2 focus:ring-zinc-200 disabled:cursor-not-allowed disabled:bg-zinc-100"
          >
            <option
              :for={provider <- crm_provider_options()}
              value={provider}
              selected={provider == @crm_config.provider}
            >
              {humanize_label(provider)}
            </option>
          </select>
        </div>

        <div>
          <label for="crm-api-base" class="block text-sm font-medium text-zinc-700">API base</label>
          <input
            id="crm-api-base"
            name="crm[api_base]"
            type="url"
            value={@crm_config.api_base || ""}
            placeholder="https://api.hubapi.com"
            disabled={!@can_manage_integrations}
            class="mt-1 block w-full rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm outline-none focus:border-zinc-500 focus:ring-2 focus:ring-zinc-200 disabled:cursor-not-allowed disabled:bg-zinc-100"
          />
        </div>

        <div>
          <label for="crm-api-token" class="block text-sm font-medium text-zinc-700">API token</label>
          <input
            id="crm-api-token"
            name="crm[api_token]"
            type="password"
            value=""
            placeholder={token_placeholder(@crm_config)}
            autocomplete="new-password"
            disabled={!@can_manage_integrations}
            class="mt-1 block w-full rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm outline-none focus:border-zinc-500 focus:ring-2 focus:ring-zinc-200 disabled:cursor-not-allowed disabled:bg-zinc-100"
          />
        </div>

        <div class="flex items-end">
          <button
            type="submit"
            disabled={!@can_manage_integrations}
            class={[
              "inline-flex min-h-10 w-full items-center justify-center gap-2 rounded-lg px-3 py-2 text-sm font-semibold shadow-sm",
              @can_manage_integrations && "bg-zinc-950 text-white hover:bg-zinc-800",
              !@can_manage_integrations && "cursor-not-allowed bg-zinc-200 text-zinc-500"
            ]}
          >
            <.icon name="hero-check" class="size-4" /> Save
          </button>
        </div>
      </form>

      <p class="mt-2 text-xs text-zinc-500">
        Leaving the token empty keeps the existing workspace token. Tokens are encrypted at rest and never displayed.
      </p>

      <p :if={@crm_connection_test} class="mt-3 text-sm text-zinc-600">
        {@crm_connection_test.message}
      </p>
    </section>

    <section class="mb-5 grid gap-4 lg:grid-cols-[1fr_1fr_1.3fr]">
      <.quota_card
        label="Daily LinkedIn actions"
        used={@quota.daily_used}
        cap={@quota.daily_cap}
        remaining={@quota.daily_remaining}
        icon="hero-bolt"
        tone="blue"
      />

      <.quota_card
        label="Weekly connection requests"
        used={@quota.weekly_connection_used}
        cap={@quota.weekly_connection_cap}
        remaining={@quota.weekly_connection_remaining}
        icon="hero-link"
        tone="emerald"
      />

      <div class="nerve-panel p-4">
        <div class="flex items-center gap-3">
          <span class="flex size-10 items-center justify-center rounded-lg bg-amber-50 text-amber-700">
            <.icon name="hero-shield-check" class="size-5" />
          </span>

          <div>
            <p class="font-semibold text-zinc-950">{quota_mode(@quota)}</p>
            <p class="text-sm text-zinc-600">
              Day {format_date(@quota.day)} - week starts {format_date(@quota.week_start)}
            </p>
          </div>
        </div>
      </div>
    </section>

    <section class="nerve-panel mb-5 p-4">
      <div class="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
        <div>
          <p class="nerve-kicker">CRM handoff</p>
          <h2 class="mt-1 text-lg font-semibold text-zinc-950">
            {length(@crm_queue)} SQL-ready prospects
          </h2>
          <p class="mt-1 text-sm text-zinc-600">
            Prospects become CRM-ready after a buying-intent reply or manual SQL handoff.
          </p>
        </div>

        <div class="flex flex-wrap items-center gap-2">
          <.pill tone="blue">{sync_pending_count(@crm_queue)} pending</.pill>
          <.pill tone="rose">{sync_failed_count(@crm_queue)} failed</.pill>
        </div>
      </div>
    </section>

    <.table id="crm-handoff" rows={@crm_queue} row_id={fn p -> "crm-#{p.id}" end}>
      <:col :let={p} label="Prospect">
        <div class="min-w-56">
          <.link navigate={~p"/prospects/#{p.id}"} class="font-semibold text-zinc-950 hover:underline">
            {p.full_name || "Prospect"}
          </.link>
          <div class="text-xs text-zinc-500">{p.title || "Role unknown"}</div>
        </div>
      </:col>

      <:col :let={p} label="Company">
        <span class="font-medium text-zinc-800">{p.company_name || "-"}</span>
      </:col>

      <:col :let={p} label="Fit">
        <.pill tone={fit_tone(p.fit_band)}>
          {p.fit_score || "-"} {p.fit_band && "(#{p.fit_band})"}
        </.pill>
      </:col>

      <:col :let={p} label="Warmth">
        <span class="font-semibold text-amber-700">{p.warmth_score || 0}</span>
      </:col>

      <:col :let={p} label="CRM ref">
        <span class="text-zinc-600">{p.external_crm_ref || "Will be created"}</span>
      </:col>

      <:col :let={p} label="Sync">
        <.pill tone={crm_sync_tone(p)}>
          {crm_sync_label(p)}
        </.pill>
      </:col>

      <:col :let={p} label="Last sync">
        <span class="text-zinc-600">{format_time(p.crm_synced_at)}</span>
      </:col>

      <:col :let={p} label="Issue">
        <span class="max-w-48 truncate text-zinc-600">{p.crm_sync_error || "-"}</span>
      </:col>

      <:col :let={p} label="Last signal">
        <span class="text-zinc-600">{format_time(p.last_event_at)}</span>
      </:col>

      <:col :let={p} label="Action">
        <button
          type="button"
          phx-click="sync_crm"
          phx-value-id={p.id}
          disabled={!@can_manage_integrations}
          class={[
            "inline-flex min-h-9 items-center gap-2 rounded-lg px-3 py-2 text-sm font-semibold shadow-sm",
            @can_manage_integrations && "bg-zinc-950 text-white hover:bg-zinc-800",
            !@can_manage_integrations && "cursor-not-allowed bg-zinc-200 text-zinc-500"
          ]}
        >
          <.icon name={sync_button_icon(p)} class="size-4" /> {sync_button_label(p)}
        </button>
      </:col>
    </.table>

    <section class="nerve-panel mt-5 p-4">
      <div class="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
        <div>
          <p class="nerve-kicker">CRM sync history</p>
          <h2 class="mt-1 text-lg font-semibold text-zinc-950">
            Recent sync attempts
          </h2>
          <p class="mt-1 text-sm text-zinc-600">
            Durable success and retry history from the CRM audit trail.
          </p>
        </div>

        <.pill tone="blue">{length(@crm_activity)} visible</.pill>
      </div>

      <div
        :if={Enum.empty?(@crm_activity)}
        class="mt-4 rounded-lg border border-dashed border-zinc-200 p-4 text-sm text-zinc-500"
      >
        No CRM sync attempts yet.
      </div>

      <div :if={!Enum.empty?(@crm_activity)} class="mt-4">
        <.table
          id="crm-sync-history"
          rows={@crm_activity}
          row_id={fn row -> "crm-activity-#{row.event.event_id}" end}
        >
          <:col :let={row} label="Prospect">
            <div class="min-w-56">
              <.link
                navigate={~p"/prospects/#{row.prospect.id}"}
                class="font-semibold text-zinc-950 hover:underline"
              >
                {row.prospect.full_name || "Prospect"}
              </.link>
              <div class="text-xs text-zinc-500">{row.prospect.company_name || "-"}</div>
            </div>
          </:col>

          <:col :let={row} label="Result">
            <.pill tone={activity_tone(row)}>
              {activity_result(row)}
            </.pill>
          </:col>

          <:col :let={row} label="CRM">
            <span class="font-medium text-zinc-800">{humanize_label(row.crm_system)}</span>
          </:col>

          <:col :let={row} label="Action">
            <span class="text-zinc-600">{humanize_label(row.action)}</span>
          </:col>

          <:col :let={row} label="Attempt">
            <span class="font-semibold text-zinc-950">Attempt {row.attempt}</span>
          </:col>

          <:col :let={row} label="Source">
            <span class="text-zinc-600">{humanize_label(row.source)}</span>
          </:col>

          <:col :let={row} label="Issue">
            <span class="max-w-48 truncate text-zinc-600">{activity_issue(row)}</span>
          </:col>

          <:col :let={row} label="When">
            <span class="text-zinc-600">{format_time(row.event.occurred_at)}</span>
          </:col>
        </.table>
      </div>
    </section>
    """
  end

  defp load_crm_queue(socket) do
    tenant = socket.assigns.current_tenant

    socket
    |> assign(:crm_config, CRM.configuration(tenant))
    |> assign(:crm_queue, Prospects.crm_handoff_queue(tenant))
    |> assign(:crm_activity, Prospects.crm_sync_activity(tenant, limit: 12))
  end

  defp authorize(socket, permission) do
    if Accounts.can?(socket.assigns.current_user, permission),
      do: :ok,
      else: {:error, :unauthorized}
  end

  defp save_crm_configuration(attrs, socket) do
    case CRM.update_configuration(socket.assigns.current_tenant, attrs) do
      {:ok, tenant, config} ->
        {:noreply,
         socket
         |> assign(:current_tenant, tenant)
         |> assign(:crm_config, config)
         |> assign(:crm_connection_test, nil)
         |> put_flash(:info, "CRM configuration saved.")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Could not save CRM configuration.")}
    end
  end

  defp test_crm_connection(socket) do
    case CRM.test_connection(socket.assigns.current_tenant) do
      {:ok, result} ->
        {:noreply,
         socket
         |> put_flash(:info, "CRM connector is reachable.")
         |> assign(:crm_connection_test, result)
         |> assign(:crm_config, CRM.configuration(socket.assigns.current_tenant))}

      {:error, result} ->
        {:noreply,
         socket
         |> put_flash(:error, result.message)
         |> assign(:crm_connection_test, result)
         |> assign(:crm_config, CRM.configuration(socket.assigns.current_tenant))}
    end
  end

  defp sync_crm(id, socket) do
    tenant = socket.assigns.current_tenant
    prospect = Prospects.get!(tenant, id)

    case CRM.sync_prospect(tenant, prospect, %{"source" => "operator"}) do
      {:ok, synced} ->
        {:noreply,
         socket
         |> put_flash(:info, "Synced #{synced.full_name || "prospect"} to CRM.")
         |> load_crm_queue()}

      {:error, {:sync_failed, failed}} ->
        {:noreply,
         socket
         |> put_flash(:error, "CRM sync failed for #{failed.full_name || "prospect"}.")
         |> load_crm_queue()}

      {:error, :not_sql} ->
        {:noreply, put_flash(socket, :error, "Only SQL-ready prospects can be synced.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not sync this prospect.")}
    end
  end

  attr :label, :string, required: true
  attr :used, :integer, required: true
  attr :cap, :integer, required: true
  attr :remaining, :integer, required: true
  attr :icon, :string, required: true
  attr :tone, :string, default: "zinc"

  defp quota_card(assigns) do
    assigns = assign(assigns, :percent, quota_percent(assigns.used, assigns.cap))

    ~H"""
    <div class="nerve-panel p-4">
      <div class="flex items-start justify-between gap-3">
        <div>
          <p class="nerve-kicker">{@label}</p>
          <p class="mt-1 text-2xl font-semibold text-zinc-950">{@remaining}</p>
          <p class="text-sm text-zinc-500">{@used} used of {@cap}</p>
        </div>

        <span class={["rounded-lg p-2", quota_icon_class(@tone)]}>
          <.icon name={@icon} class="size-5" />
        </span>
      </div>

      <div class="mt-4 h-2 overflow-hidden rounded-full bg-zinc-100">
        <div class={["h-full rounded-full", quota_bar_class(@tone)]} style={"width: #{@percent}%"} />
      </div>
    </div>
    """
  end

  attr :tone, :string, default: "zinc"
  slot :inner_block, required: true

  defp pill(assigns) do
    ~H"""
    <span class={[
      "inline-flex items-center rounded-md px-2 py-1 text-xs font-semibold",
      pill_class(@tone)
    ]}>
      {render_slot(@inner_block)}
    </span>
    """
  end

  defp quota_percent(_used, 0), do: 0
  defp quota_percent(used, cap), do: min(100, round(used / cap * 100))

  defp quota_mode(%{warmup_started_on: nil}), do: "Full quota mode"
  defp quota_mode(%{warmup_started_on: date}), do: "Warm-up active since #{format_date(date)}"

  defp fit_tone("priority"), do: "emerald"
  defp fit_tone("discard"), do: "zinc"
  defp fit_tone(_), do: "blue"

  defp sync_pending_count(queue), do: Enum.count(queue, &(&1.crm_sync_status == "pending"))
  defp sync_failed_count(queue), do: Enum.count(queue, &(&1.crm_sync_status == "failed"))

  defp crm_sync_label(%{crm_sync_status: "synced"}), do: "Synced"
  defp crm_sync_label(%{crm_sync_status: "failed"}), do: "Failed"
  defp crm_sync_label(%{crm_sync_status: "pending"}), do: "Ready to sync"
  defp crm_sync_label(_prospect), do: "Not ready"

  defp crm_sync_tone(%{crm_sync_status: "synced"}), do: "emerald"
  defp crm_sync_tone(%{crm_sync_status: "failed"}), do: "rose"
  defp crm_sync_tone(%{crm_sync_status: "pending"}), do: "blue"
  defp crm_sync_tone(_prospect), do: "zinc"

  defp sync_button_label(%{crm_sync_status: "failed"}), do: "Retry"
  defp sync_button_label(%{crm_sync_status: "synced"}), do: "Sync again"
  defp sync_button_label(_prospect), do: "Sync now"

  defp sync_button_icon(%{crm_sync_status: "failed"}), do: "hero-arrow-path"
  defp sync_button_icon(%{crm_sync_status: "synced"}), do: "hero-arrow-path"
  defp sync_button_icon(_prospect), do: "hero-cloud-arrow-up"

  defp crm_provider_options, do: ["mock", "hubspot"]

  defp source_label(:workspace), do: "Workspace settings"
  defp source_label(:environment), do: "Environment default"
  defp source_label(_source), do: "Default"

  defp source_tone(:workspace), do: "emerald"
  defp source_tone(:environment), do: "blue"
  defp source_tone(_source), do: "zinc"

  defp token_placeholder(%{credential_status: :configured}),
    do: "Leave blank to keep current token"

  defp token_placeholder(_config), do: "Paste private app token"

  defp credential_label(:configured), do: "Configured"
  defp credential_label(:not_required), do: "Not required"
  defp credential_label(:missing), do: "Missing"
  defp credential_label(_status), do: "Unknown"

  defp credential_tone(:configured), do: "emerald"
  defp credential_tone(:not_required), do: "blue"
  defp credential_tone(:missing), do: "rose"
  defp credential_tone(_status), do: "zinc"

  defp readiness_label(%{ready: true}), do: "Ready"
  defp readiness_label(_config), do: "Needs setup"

  defp readiness_tone(%{ready: true}), do: "emerald"
  defp readiness_tone(_config), do: "rose"

  defp connection_test_label(nil), do: "Not tested"
  defp connection_test_label(%{status: :ok}), do: "Reachable"
  defp connection_test_label(%{status: :error}), do: "Failed"
  defp connection_test_label(_test), do: "Unknown"

  defp connection_test_tone(nil), do: "zinc"
  defp connection_test_tone(%{status: :ok}), do: "emerald"
  defp connection_test_tone(%{status: :error}), do: "rose"
  defp connection_test_tone(_test), do: "zinc"

  defp activity_tone(%{event: %{event_type: "crm_sync_succeeded"}}), do: "emerald"
  defp activity_tone(%{event: %{event_type: "crm_sync_failed"}}), do: "rose"
  defp activity_tone(_row), do: "zinc"

  defp activity_result(%{event: %{event_type: "crm_sync_succeeded"}}), do: "Success"
  defp activity_result(%{event: %{event_type: "crm_sync_failed"}}), do: "Failed"
  defp activity_result(%{result: result}), do: humanize_label(result)

  defp activity_issue(%{event: %{event_type: "crm_sync_succeeded"}}), do: "-"
  defp activity_issue(%{failure_kind: "none"}), do: "-"
  defp activity_issue(%{failure_kind: failure_kind}), do: humanize_label(failure_kind)

  defp humanize_label(nil), do: "-"

  defp humanize_label(label) do
    label
    |> to_string()
    |> String.replace("_", " ")
    |> String.split(" ", trim: true)
    |> Enum.map_join(" ", &String.capitalize/1)
    |> case do
      "" -> "-"
      humanized -> humanized
    end
  end

  defp config_value(nil), do: "-"
  defp config_value(""), do: "-"
  defp config_value(value), do: value

  defp pill_class("emerald"), do: "bg-emerald-50 text-emerald-700 ring-1 ring-emerald-200"
  defp pill_class("blue"), do: "bg-blue-50 text-blue-700 ring-1 ring-blue-200"
  defp pill_class("rose"), do: "bg-rose-50 text-rose-700 ring-1 ring-rose-200"
  defp pill_class(_), do: "bg-zinc-100 text-zinc-600 ring-1 ring-zinc-200"

  defp quota_icon_class("emerald"), do: "bg-emerald-50 text-emerald-700"
  defp quota_icon_class("blue"), do: "bg-blue-50 text-blue-700"
  defp quota_icon_class(_), do: "bg-zinc-100 text-zinc-600"

  defp quota_bar_class("emerald"), do: "bg-emerald-500"
  defp quota_bar_class("blue"), do: "bg-blue-500"
  defp quota_bar_class(_), do: "bg-zinc-500"

  defp format_date(nil), do: "-"
  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%b %d")

  defp format_time(nil), do: "-"
  defp format_time(%DateTime{} = datetime), do: Calendar.strftime(datetime, "%b %d %H:%M")
end
