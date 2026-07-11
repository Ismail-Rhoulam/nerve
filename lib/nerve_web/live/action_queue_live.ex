defmodule NerveWeb.ActionQueueLive do
  @moduledoc """
  The day's action queue (.docs/07 morning step). Fit-prioritized; shows the 30/day
  budget and the 1-action/3–5-day cadence. The operator executes manually in the
  pilot — this surface recommends and records, it does not act.
  """
  use NerveWeb, :live_view

  alias Nerve.Pilot

  @daily_cap 30

  @impl true
  def mount(_params, _session, socket) do
    queue = Pilot.action_queue(socket.assigns.current_tenant)
    {:ok, assign(socket, queue: queue, daily_cap: @daily_cap, page_title: "Action queue")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Today's action queue
      <:subtitle>
        Hard cap {@daily_cap} actions/day · max 1 action per prospect per 3–5 days · randomized timing
      </:subtitle>
    </.header>

    <div class="mb-4 rounded-lg bg-amber-50 px-4 py-2 text-sm text-amber-900">
      Pilot runs <strong>below</strong>
      safe limits — validating signal quality, not throughput. {length(@queue)} prospects qualify; execute at most {@daily_cap} actions today.
    </div>

    <.table
      id="queue"
      rows={Enum.with_index(@queue, 1)}
      row_click={fn {p, _} -> JS.navigate(~p"/prospects/#{p.id}") end}
    >
      <:col :let={{_p, i}} label="#">{i}</:col>
      <:col :let={{p, _i}} label="Name">{p.full_name || "—"}</:col>
      <:col :let={{p, _i}} label="Fit">{p.fit_score} ({p.fit_band})</:col>
      <:col :let={{p, _i}} label="Warmth">{p.warmth_score}</:col>
      <:col :let={{p, _i}} label="Next step">{next_step(p)}</:col>
    </.table>
    """
  end

  # The engagement sequence (.docs/04 §3): follow → like → comment → connect → wait.
  defp next_step(%{connected: true}), do: "wait for warmth / outreach"

  defp next_step(%{connection_sent_at: sent}) when not is_nil(sent),
    do: "awaiting connection accept"

  defp next_step(%{status: "suspect"}), do: "follow"
  defp next_step(_), do: "like recent post → comment (approve) → connect"
end
