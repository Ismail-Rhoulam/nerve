defmodule NerveWeb.DashboardLive do
  @moduledoc "Pilot dashboard — the Day-14 success-bar funnel from the real event log (.docs/07)."
  use NerveWeb, :live_view

  alias Nerve.Pilot

  @impl true
  def mount(_params, _session, socket) do
    tenant = socket.assigns.current_tenant
    since = DateTime.add(DateTime.utc_now(), -30 * 86_400, :second)
    {:ok, assign(socket, metrics: Pilot.funnel_metrics(tenant, since), page_title: "Dashboard")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Pilot dashboard
      <:subtitle>{@current_tenant.name} — last 30 days from the real event funnel</:subtitle>
    </.header>

    <div class="mt-6 grid grid-cols-2 gap-4 sm:grid-cols-3 lg:grid-cols-4">
      <.metric label="Suspects imported" value={@metrics.suspects_imported} />
      <.metric label="Connections sent" value={@metrics.connections_sent} />
      <.metric label="Accepted" value={@metrics.connections_accepted} />
      <.metric
        label="Accept rate"
        value={percent(@metrics.connection_accept_rate)}
        pass={@metrics.connection_accept_rate >= 0.30}
      />
      <.metric
        label="Warmth crossings"
        value={@metrics.warmth_threshold_crossings}
        pass={@metrics.warmth_threshold_crossings >= 15}
      />
      <.metric label="Messages sent" value={@metrics.messages_sent} />
      <.metric
        label="Reply rate"
        value={percent(@metrics.reply_rate)}
        pass={@metrics.reply_rate >= 0.15}
      />
      <.metric label="SQLs" value={@metrics.sqls} pass={@metrics.sqls >= 1} />
      <.metric
        label="Account warnings"
        value={@metrics.account_warnings}
        pass={@metrics.account_warnings == 0}
        danger={@metrics.account_warnings > 0}
      />
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :pass, :boolean, default: nil
  attr :danger, :boolean, default: false

  defp metric(assigns) do
    ~H"""
    <div class={[
      "rounded-xl border bg-white p-4",
      @danger && "border-rose-300",
      @pass == true && "border-emerald-300",
      (@pass == nil and not @danger) && "border-zinc-200"
    ]}>
      <div class="text-2xl font-semibold text-zinc-900">{@value}</div>
      <div class="mt-1 text-xs uppercase tracking-wide text-zinc-500">{@label}</div>
    </div>
    """
  end

  defp percent(ratio), do: "#{round(ratio * 100)}%"
end
