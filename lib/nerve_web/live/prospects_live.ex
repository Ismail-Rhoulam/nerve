defmodule NerveWeb.ProspectsLive do
  @moduledoc "Prospect list with Fit/Warmth and lifecycle status."
  use NerveWeb, :live_view

  alias Nerve.Prospects

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Prospects") |> load()}
  end

  defp load(socket) do
    prospects = Prospects.list(socket.assigns.current_tenant)

    socket
    |> assign(prospect_stats: prospect_stats(prospects))
    |> stream(:prospects, prospects, reset: true)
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
      <.stat label="Connected" value={@prospect_stats.connected} icon="hero-link" tone="blue" />
      <.stat label="Ready warmth" value={@prospect_stats.warm} icon="hero-fire" tone="amber" />
    </section>

    <.table
      id="prospects"
      rows={@streams.prospects}
      row_click={fn {_id, p} -> JS.navigate(~p"/prospects/#{p.id}") end}
    >
      <:col :let={{_id, p}} label="Prospect">
        <div class="min-w-48">
          <div class="font-semibold text-zinc-950">{p.full_name || "-"}</div>

          <div class="text-xs text-zinc-500">{p.title || "Role unknown"}</div>
        </div>
      </:col>

      <:col :let={{_id, p}} label="Company">
        <span class="font-medium text-zinc-800">{p.company_name || "-"}</span>
      </:col>

      <:col :let={{_id, p}} label="Fit">
        <.pill tone={fit_tone(p.fit_band)}>
          {p.fit_score || "-"} {p.fit_band && "(#{p.fit_band})"}
        </.pill>
      </:col>

      <:col :let={{_id, p}} label="Warmth">
        <div class="flex min-w-28 items-center gap-2">
          <div class="h-2 w-16 overflow-hidden rounded-full bg-zinc-100">
            <div class="h-full rounded-full bg-amber-500" style={"width: #{p.warmth_score || 0}%"} />
          </div>
          <span class="font-semibold text-zinc-800">{p.warmth_score || 0}</span>
        </div>
      </:col>

      <:col :let={{_id, p}} label="Connected">
        <.pill tone={if p.connected, do: "emerald", else: "zinc"}>
          {if p.connected, do: "yes", else: "no"}
        </.pill>
      </:col>

      <:col :let={{_id, p}} label="Status">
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

  defp prospect_stats(prospects) do
    %{
      total: length(prospects),
      priority: Enum.count(prospects, &(&1.fit_band == "priority")),
      connected: Enum.count(prospects, & &1.connected),
      warm: Enum.count(prospects, &((&1.warmth_score || 0) >= 40))
    }
  end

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
