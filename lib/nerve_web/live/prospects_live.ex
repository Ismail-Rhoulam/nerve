defmodule NerveWeb.ProspectsLive do
  @moduledoc "Prospect list with Fit/Warmth and lifecycle status."
  use NerveWeb, :live_view

  alias Nerve.Prospects

  @default_filters %{
    q: "",
    status: "",
    fit_band: "",
    source_band: "",
    sort: "priority"
  }

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Prospects", filters: @default_filters) |> load()}
  end

  @impl true
  def handle_event("filter", %{"filters" => params}, socket) do
    {:noreply, socket |> assign(filters: normalize_filters(params)) |> load()}
  end

  def handle_event("reset_filters", _params, socket) do
    {:noreply, socket |> assign(filters: @default_filters) |> load()}
  end

  defp load(socket) do
    tenant = socket.assigns.current_tenant
    filters = socket.assigns.filters
    all_entries = Prospects.priority_queue(tenant)
    entries = Prospects.priority_queue(tenant, filter_opts(filters))

    socket
    |> assign(filters_form: to_form(form_params(filters), as: :filters))
    |> assign(prospect_stats: prospect_stats(entries))
    |> assign(prospect_entries: entries)
    |> assign(total_prospects: length(all_entries))
    |> assign(visible_prospects: length(entries))
    |> assign(active_filters: active_filter_count(filters))
    |> assign(source_options: source_options(all_entries))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Prospects
      <:subtitle>Fit allocates the daily action budget; Warmth earns the message.</:subtitle>
    </.header>

    <section class="nerve-panel mb-5 p-4">
      <.form
        for={@filters_form}
        id="prospect-filters"
        phx-change="filter"
        phx-submit="filter"
        class="grid gap-3 xl:grid-cols-[minmax(18rem,2fr)_repeat(4,minmax(9rem,1fr))_auto]"
      >
        <.input
          field={@filters_form[:q]}
          label="Search"
          placeholder="Name, company, role, signal"
        />

        <.input
          field={@filters_form[:status]}
          type="select"
          label="Status"
          prompt="All statuses"
          options={status_options()}
        />

        <.input
          field={@filters_form[:fit_band]}
          type="select"
          label="Fit band"
          prompt="All bands"
          options={fit_band_options()}
        />

        <.input
          field={@filters_form[:source_band]}
          type="select"
          label="Source"
          prompt="All sources"
          options={@source_options}
        />

        <.input
          field={@filters_form[:sort]}
          type="select"
          label="Sort"
          options={sort_options()}
        />

        <div class="flex items-end">
          <button
            type="button"
            phx-click="reset_filters"
            class="inline-flex min-h-9 w-full items-center justify-center gap-2 rounded-lg border border-zinc-200 bg-white px-3 py-2 text-sm font-semibold text-zinc-700 shadow-sm transition hover:bg-zinc-50"
          >
            <.icon name="hero-arrow-path" class="size-4" /> Reset
          </button>
        </div>
      </.form>

      <div class="mt-4 flex flex-wrap items-center gap-2 text-sm text-zinc-600">
        <.pill tone={if @active_filters > 0, do: "blue", else: "zinc"}>
          {@visible_prospects} shown
        </.pill>
        <span>from {@total_prospects} total prospects</span>
        <span :if={@active_filters > 0} class="text-zinc-400">
          {@active_filters} active filters
        </span>
      </div>
    </section>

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
        <div class="min-w-40">
          <span class="font-medium text-zinc-800">{p.company_name || "-"}</span>

          <div class="mt-1">
            <.pill tone="zinc">{source_label(p)}</.pill>
          </div>
        </div>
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

      <:col :let={entry} label="Decision">
        <div class="max-w-xl">
          <div class="flex flex-wrap items-center gap-2">
            <.pill tone={action_level_tone(entry.decision.action_level)}>
              {action_level_label(entry.decision.action_level)}
            </.pill>
            <span class="font-medium text-zinc-900">{entry.decision.summary}</span>
          </div>

          <p class="mt-1 text-xs leading-5 text-zinc-500">{entry.reason}</p>

          <div class="mt-2 flex flex-wrap gap-1">
            <span
              :for={signal <- decision_signals(entry)}
              class="inline-flex rounded-md bg-zinc-50 px-2 py-1 text-xs font-medium text-zinc-600 ring-1 ring-zinc-200"
            >
              {signal}
            </span>
          </div>

          <p :if={first_risk(entry)} class="mt-2 text-xs font-medium text-rose-700">
            {first_risk(entry)}
          </p>
        </div>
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

    <div
      :if={@prospect_entries == []}
      class="mt-4 rounded-lg border border-dashed border-zinc-300 bg-white p-8 text-center"
    >
      <p class="text-sm font-semibold text-zinc-900">No prospects match these filters.</p>
      <p class="mt-1 text-sm text-zinc-500">Reset filters or run discovery to widen the queue.</p>
    </div>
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

  defp normalize_filters(params) when is_map(params) do
    %{
      q: string_filter(params["q"]),
      status: string_filter(params["status"]),
      fit_band: string_filter(params["fit_band"]),
      source_band: string_filter(params["source_band"]),
      sort: nil_if_blank(string_filter(params["sort"])) || "priority"
    }
  end

  defp filter_opts(filters) do
    [
      query: nil_if_blank(filters.q),
      status: nil_if_blank(filters.status),
      fit_band: nil_if_blank(filters.fit_band),
      source_band: nil_if_blank(filters.source_band),
      sort: filters.sort
    ]
  end

  defp form_params(filters) do
    %{
      "q" => filters.q,
      "status" => filters.status,
      "fit_band" => filters.fit_band,
      "source_band" => filters.source_band,
      "sort" => filters.sort
    }
  end

  defp active_filter_count(filters) do
    [filters.q, filters.status, filters.fit_band, filters.source_band]
    |> Enum.count(&(nil_if_blank(&1) != nil))
  end

  defp string_filter(nil), do: ""

  defp string_filter(value) do
    value
    |> to_string()
    |> String.trim()
  end

  defp nil_if_blank(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp nil_if_blank(_value), do: nil

  defp source_options(entries) do
    entries
    |> Enum.map(&source_band(&1.prospect))
    |> Enum.reject(&blank?/1)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(&{humanize_label(&1), &1})
  end

  defp status_options do
    [
      {"Suspect", "suspect"},
      {"Qualified", "qualified"},
      {"Engaging", "engaging"},
      {"Warm", "warm"},
      {"SQL", "sql"},
      {"Frozen", "frozen"},
      {"Discarded", "discarded"}
    ]
  end

  defp fit_band_options do
    [{"Priority", "priority"}, {"Standard", "standard"}, {"Discard", "discard"}]
  end

  defp sort_options do
    [
      {"Priority queue", "priority"},
      {"Highest Fit", "fit"},
      {"Highest Warmth", "warmth"},
      {"Latest signal", "last_signal"},
      {"Newest import", "imported"},
      {"Name", "name"}
    ]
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

  defp action_level_label(:act_now), do: "Act now"
  defp action_level_label(:prepare), do: "Prepare"
  defp action_level_label(:wait), do: "Wait"
  defp action_level_label(:hold), do: "Hold"
  defp action_level_label(:stop), do: "Stop"

  defp action_level_tone(:act_now), do: "emerald"
  defp action_level_tone(:prepare), do: "blue"
  defp action_level_tone(:wait), do: "amber"
  defp action_level_tone(:hold), do: "zinc"
  defp action_level_tone(:stop), do: "rose"

  defp decision_signals(entry) do
    Enum.take(entry.decision.fit_reasons, 2) ++ Enum.take(entry.decision.warmth_reasons, 2)
  end

  defp first_risk(entry), do: List.first(entry.decision.risk_flags)

  defp source_label(prospect) do
    prospect
    |> source_band()
    |> case do
      nil -> "Unknown source"
      source -> humanize_label(source)
    end
  end

  defp source_band(%{fit_features: features}) when is_map(features) do
    Map.get(features, "source_band") || Map.get(features, :source_band)
  end

  defp source_band(_prospect), do: nil

  defp humanize_label(value) do
    value
    |> to_string()
    |> String.replace("_", " ")
    |> String.capitalize()
  end

  defp blank?(nil), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_value), do: false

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
