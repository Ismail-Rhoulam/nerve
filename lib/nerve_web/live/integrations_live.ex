defmodule NerveWeb.IntegrationsLive do
  @moduledoc "CRM handoff and LinkedIn quota visibility for the current workspace."
  use NerveWeb, :live_view

  alias Nerve.{Prospects, Scheduler}

  @impl true
  def mount(_params, _session, socket) do
    tenant = socket.assigns.current_tenant

    {:ok,
     socket
     |> assign(page_title: "Integrations")
     |> assign(:quota, Scheduler.quota_snapshot(tenant.id))
     |> assign(:crm_queue, Prospects.crm_handoff_queue(tenant))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Integrations
      <:subtitle>CRM handoff readiness and LinkedIn action limits for this workspace.</:subtitle>
    </.header>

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
              Day {format_date(@quota.day)} · week starts {format_date(@quota.week_start)}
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

        <.pill tone="zinc">API sync pending</.pill>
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
        <span class="text-zinc-600">{p.external_crm_ref || "Not synced"}</span>
      </:col>

      <:col :let={p} label="Last signal">
        <span class="text-zinc-600">{format_time(p.last_event_at)}</span>
      </:col>
    </.table>
    """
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

  defp pill_class("emerald"), do: "bg-emerald-50 text-emerald-700 ring-1 ring-emerald-200"
  defp pill_class("blue"), do: "bg-blue-50 text-blue-700 ring-1 ring-blue-200"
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
