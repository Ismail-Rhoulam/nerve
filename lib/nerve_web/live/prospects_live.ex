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
    stream(socket, :prospects, prospects, reset: true)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Prospects
      <:subtitle>Fit allocates the daily action budget; Warmth earns the message.</:subtitle>
    </.header>

    <.table
      id="prospects"
      rows={@streams.prospects}
      row_click={fn {_id, p} -> JS.navigate(~p"/prospects/#{p.id}") end}
    >
      <:col :let={{_id, p}} label="Name">{p.full_name || "—"}</:col>
      <:col :let={{_id, p}} label="Company">{p.company_name || "—"}</:col>
      <:col :let={{_id, p}} label="Fit">
        <span class={fit_class(p.fit_band)}>{p.fit_score || "—"} {p.fit_band && "(#{p.fit_band})"}</span>
      </:col>
      <:col :let={{_id, p}} label="Warmth">{p.warmth_score}</:col>
      <:col :let={{_id, p}} label="Connected">{if p.connected, do: "yes", else: "no"}</:col>
      <:col :let={{_id, p}} label="Status">{p.status}</:col>
    </.table>
    """
  end

  defp fit_class("priority"), do: "font-semibold text-emerald-700"
  defp fit_class("discard"), do: "text-zinc-400"
  defp fit_class(_), do: "text-zinc-700"
end
