defmodule NerveWeb.ProspectsLive do
  @moduledoc "Prospect list with Fit/Warmth and lifecycle status."
  use NerveWeb, :live_view

  alias Nerve.Prospects

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Prospects") |> load()}
  end

  defp load(socket) do
    entries = Prospects.priority_queue(socket.assigns.current_tenant)

    socket
    |> assign(prospect_stats: prospect_stats(entries))
    |> assign(prospect_entries: entries)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Prospects
      <:subtitle>Fit allocates the daily action budget; Warmth earns the message.</:subtitle>
    </.header>

    <section class="mb-5 grid gap-4 sm:grid-cols-2 xl:grid-cols-4">
      <.stat label="Total prospects" value={@prospect_stats.total} icon="hero-users" />
      <.stat label="Priority Fit" value={@prospect_stats.priority} icon="hero-bolt" tone="emerald" />
      <.stat
        label="Ready outreach"
        value={@prospect_stats.ready}
        icon="hero-check-circle"
        tone="emerald"
      />
      <.stat
        label="Needs connection"
        value={@prospect_stats.needs_connection}
        icon="hero-link"
        tone="blue"
      />
    </section>

    <.table
      id="prospects"
      rows={@prospect_entries}
      row_id={fn entry -> "prospect-#{entry.prospect.id}" end}
      row_click={fn entry -> JS.navigate(~p"/prospects/#{entry.prospect.id}") end}
    >
      <:col :let={entry} label="Prospect">
        <% p = entry.prospect %>
        <div class="min-w-48">
          <div class="font-semibold text-zinc-950">{p.full_name || "-"}</div>

          <div class="text-xs text-zinc-500">{p.title || "Role unknown"}</div>
        </div>
      </:col>

      <:col :let={entry} label="Company">
        <% p = entry.prospect %>
        <span class="font-medium text-zinc-800">{p.company_name || "-"}</span>
      </:col>

      <:col :let={entry} label="Priority">
        <.pill tone={category_tone(entry.category)}>
          {category_label(entry.category)}
        </.pill>
      </:col>

      <:col :let={entry} label="Fit">
        <% p = entry.prospect %>
        <.pill tone={fit_tone(p.fit_band)}>
          {p.fit_score || "-"} {p.fit_band && "(#{p.fit_band})"}
        </.pill>
      </:col>

      <:col :let={entry} label="Warmth">
        <% p = entry.prospect %>
        <div class="flex min-w-28 items-center gap-2">
          <div class="h-2 w-16 overflow-hidden rounded-full bg-zinc-100">
            <div class="h-full rounded-full bg-amber-500" style={"width: #{p.warmth_score || 0}%"} />
          </div>
          <span class="font-semibold text-zinc-800">{p.warmth_score || 0}</span>
        </div>
      </:col>

      <:col :let={entry} label="Next action">
        <span class="font-medium text-zinc-900">{entry.next_action}</span>
      </:col>

      <:col :let={entry} label="Why">
        <span class="text-zinc-600">{entry.reason}</span>
      </:col>

      <:col :let={entry} label="Connected">
        <% p = entry.prospect %>
        <.pill tone={if p.connected, do: "emerald", else: "zinc"}>
          {if p.connected, do: "yes", else: "no"}
        </.pill>
      </:col>

      <:col :let={entry} label="Status">
        <% p = entry.prospect %>
        <.pill tone={status_tone(p.status)}>{p.status}</.pill>
      </:col>
    </.table>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :icon, :string, required: true
  attr :tone, :string, default: "zinc"

  defp stat(assigns) do
    ~H"""
    <div class="nerve-panel p-4">
      <div class="flex items-center justify-between gap-3">
        <div>
          <p class="nerve-kicker">{@label}</p>

          <p class="mt-1 text-2xl font-semibold text-zinc-950">{@value}</p>
        </div>

        <span class={["rounded-lg p-2", stat_icon_class(@tone)]}>
          <.icon name={@icon} class="size-5" />
        </span>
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

  defp prospect_stats(entries) do
    prospects = Enum.map(entries, & &1.prospect)

    %{
      total: length(prospects),
      priority: Enum.count(prospects, &(&1.fit_band == "priority")),
      ready: Enum.count(entries, &(&1.category == :ready_for_outreach)),
      needs_connection: Enum.count(entries, &(&1.category == :needs_connection))
    }
  end

  defp category_label(:ready_for_outreach), do: "Ready for outreach"
  defp category_label(:needs_connection), do: "Needs connection"
  defp category_label(:warming_up), do: "Warming up"
  defp category_label(:low_fit), do: "Low Fit"
  defp category_label(:paused_or_done), do: "Paused or done"

  defp category_tone(:ready_for_outreach), do: "emerald"
  defp category_tone(:needs_connection), do: "blue"
  defp category_tone(:warming_up), do: "amber"
  defp category_tone(_), do: "zinc"

  defp fit_tone("priority"), do: "emerald"
  defp fit_tone("discard"), do: "zinc"
  defp fit_tone(_), do: "blue"

  defp status_tone(status) when status in ~w(warm sql), do: "emerald"
  defp status_tone(status) when status in ~w(engaging qualified), do: "blue"
  defp status_tone(status) when status in ~w(frozen discarded), do: "rose"
  defp status_tone(_), do: "zinc"

  defp pill_class("emerald"), do: "bg-emerald-50 text-emerald-700 ring-1 ring-emerald-200"
  defp pill_class("blue"), do: "bg-blue-50 text-blue-700 ring-1 ring-blue-200"
  defp pill_class("amber"), do: "bg-amber-50 text-amber-800 ring-1 ring-amber-200"
  defp pill_class("rose"), do: "bg-rose-50 text-rose-700 ring-1 ring-rose-200"
  defp pill_class(_), do: "bg-zinc-100 text-zinc-600 ring-1 ring-zinc-200"

  defp stat_icon_class("emerald"), do: "bg-emerald-50 text-emerald-700"
  defp stat_icon_class("blue"), do: "bg-blue-50 text-blue-700"
  defp stat_icon_class("amber"), do: "bg-amber-50 text-amber-700"
  defp stat_icon_class(_), do: "bg-zinc-100 text-zinc-600"
end
