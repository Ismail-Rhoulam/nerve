defmodule NerveWeb.DashboardLive do
  @moduledoc "Pilot dashboard: the Day-14 success-bar funnel from the real event log."
  use NerveWeb, :live_view

  alias Nerve.{Pilot, Scheduler}

  @impl true
  def mount(_params, _session, socket) do
    tenant = socket.assigns.current_tenant
    since = DateTime.add(DateTime.utc_now(), -30 * 86_400, :second)

    {:ok,
     assign(socket,
       metrics: Pilot.funnel_metrics(tenant, since),
       quota: Scheduler.quota_status(tenant.id),
       page_title: "Dashboard"
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Pilot dashboard
      <:subtitle>{@current_tenant.name} - last 30 days from the real event funnel</:subtitle>
    </.header>

    <section class="mb-5 grid gap-4 xl:grid-cols-[1.35fr_1fr_1fr]">
      <div class="nerve-panel p-5">
        <p class="nerve-kicker">Pilot health</p>

        <div class="mt-3 grid gap-4 sm:grid-cols-3">
          <.status_fact
            label="Connection accept"
            value={percent(@metrics.connection_accept_rate)}
            tone={if @metrics.connection_accept_rate >= 0.30, do: "good", else: "watch"}
          />
          <.status_fact
            label="Reply rate"
            value={percent(@metrics.reply_rate)}
            tone={if @metrics.reply_rate >= 0.15, do: "good", else: "watch"}
          />
          <.status_fact
            label="Account warnings"
            value={@metrics.account_warnings}
            tone={if @metrics.account_warnings == 0, do: "good", else: "danger"}
          />
        </div>
      </div>

      <div class="nerve-panel p-5">
        <p class="nerve-kicker">LinkedIn safety</p>

        <div class="mt-3 grid gap-3">
          <.status_fact
            label="Daily actions left"
            value={"#{@quota.daily_remaining}/#{@quota.daily_cap}"}
            tone={quota_tone(@quota.status)}
          />
          <.status_fact
            label="Weekly connections left"
            value={"#{@quota.weekly_connection_remaining}/#{@quota.weekly_connection_cap}"}
            tone={quota_tone(@quota.status)}
          />
        </div>

        <p class="mt-3 text-sm font-medium text-zinc-700">{@quota.status_label}</p>
      </div>

      <div class="nerve-panel p-5">
        <p class="nerve-kicker">Operating mode</p>

        <div class="mt-3 flex items-center gap-3">
          <span class="flex size-10 items-center justify-center rounded-lg bg-emerald-50 text-emerald-700">
            <.icon name="hero-shield-check" class="size-5" />
          </span>

          <div>
            <p class="font-semibold text-zinc-950">Human approval active</p>

            <p class="text-sm text-zinc-600">Drafts wait for review before outreach is sent.</p>
          </div>
        </div>
      </div>
    </section>

    <div class="grid grid-cols-2 gap-4 sm:grid-cols-3 xl:grid-cols-5">
      <.metric icon="hero-user-plus" label="Suspects imported" value={@metrics.suspects_imported} />
      <.metric icon="hero-paper-airplane" label="Connections sent" value={@metrics.connections_sent} />
      <.metric icon="hero-hand-thumb-up" label="Accepted" value={@metrics.connections_accepted} />
      <.metric
        icon="hero-chart-pie"
        label="Accept rate"
        value={percent(@metrics.connection_accept_rate)}
        pass={@metrics.connection_accept_rate >= 0.30}
      />
      <.metric
        icon="hero-fire"
        label="Warmth crossings"
        value={@metrics.warmth_threshold_crossings}
        pass={@metrics.warmth_threshold_crossings >= 15}
      />
      <.metric
        icon="hero-chat-bubble-left-right"
        label="Messages sent"
        value={@metrics.messages_sent}
      />
      <.metric
        icon="hero-arrow-path-rounded-square"
        label="Reply rate"
        value={percent(@metrics.reply_rate)}
        pass={@metrics.reply_rate >= 0.15}
      />
      <.metric icon="hero-briefcase" label="SQLs" value={@metrics.sqls} pass={@metrics.sqls >= 1} />
      <.metric
        icon="hero-exclamation-triangle"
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
  attr :icon, :string, required: true
  attr :pass, :boolean, default: nil
  attr :danger, :boolean, default: false

  defp metric(assigns) do
    ~H"""
    <div class={[
      "nerve-panel p-4",
      @danger && "border-rose-300 bg-rose-50",
      @pass == true && "border-emerald-300",
      (@pass == nil and not @danger) && "border-zinc-200"
    ]}>
      <div class="flex items-start justify-between gap-3">
        <div>
          <div class="text-2xl font-semibold text-zinc-950">{@value}</div>

          <div class="mt-1 text-xs font-semibold uppercase tracking-wide text-zinc-500">
            {@label}
          </div>
        </div>

        <span class="rounded-lg bg-zinc-100 p-2 text-zinc-500">
          <.icon name={@icon} class="size-5" />
        </span>
      </div>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :tone, :string, required: true

  defp status_fact(assigns) do
    ~H"""
    <div class="rounded-lg border border-zinc-200 bg-zinc-50 p-3">
      <div class={["text-lg font-semibold", tone_class(@tone)]}>{@value}</div>

      <div class="mt-1 text-xs font-medium text-zinc-500">{@label}</div>
    </div>
    """
  end

  defp percent(ratio), do: "#{round(ratio * 100)}%"
  defp tone_class("good"), do: "text-emerald-700"
  defp tone_class("watch"), do: "text-amber-700"
  defp tone_class("danger"), do: "text-rose-700"

  defp quota_tone(:blocked), do: "danger"
  defp quota_tone(:watch), do: "watch"
  defp quota_tone(_status), do: "good"
end
