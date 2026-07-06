defmodule NerveWeb.EventLogLive do
  @moduledoc """
  Fast same-day inbound-event logging into the real event schema.
  """
  use NerveWeb, :live_view

  alias Nerve.{Pilot, Prospects}

  @impl true
  def mount(_params, _session, socket) do
    prospects = Prospects.list(socket.assigns.current_tenant)

    {:ok,
     socket
     |> assign(page_title: "Log event", prospects: prospects, last: nil)
     |> assign(form: to_form(%{"prospect_id" => "", "event_type" => "connection_accepted"}))}
  end

  @impl true
  def handle_event("log", %{"prospect_id" => prospect_id, "event_type" => type}, socket)
      when prospect_id != "" do
    tenant = socket.assigns.current_tenant
    prospect = Prospects.get!(tenant, prospect_id)

    case Pilot.log_inbound(tenant, prospect, type) do
      {:ok, %{prospect: updated, eligible: eligible}} ->
        msg =
          "Logged #{type} for #{updated.full_name || "prospect"} - warmth #{updated.warmth_score}" <>
            if eligible, do: " - now outreach-eligible", else: ""

        {:noreply,
         socket
         |> put_flash(:info, msg)
         |> assign(prospects: Prospects.list(tenant), last: msg)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Could not log: #{inspect(reason)}")}
    end
  end

  def handle_event("log", _params, socket),
    do: {:noreply, put_flash(socket, :error, "Pick a prospect first.")}

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Log inbound event
      <:subtitle>Record real prospect signals and recompute Warmth immediately.</:subtitle>
    </.header>

    <section class="grid gap-5 lg:grid-cols-[1fr_0.8fr]">
      <div class="nerve-panel p-5">
        <div class="mb-4 flex items-center gap-3">
          <span class="flex size-10 items-center justify-center rounded-lg bg-amber-50 text-amber-700">
            <.icon name="hero-signal" class="size-5" />
          </span>

          <div>
            <p class="font-semibold text-zinc-950">Inbound signal</p>

            <p class="text-sm text-zinc-600">Use this when a prospect acts first.</p>
          </div>
        </div>

        <.form for={@form} phx-submit="log" class="grid gap-4 sm:grid-cols-2">
          <.input
            field={@form[:prospect_id]}
            type="select"
            label="Prospect"
            prompt="Select..."
            options={Enum.map(@prospects, &{&1.full_name || &1.id, &1.id})}
          />
          <.input
            field={@form[:event_type]}
            type="select"
            label="Event"
            options={Enum.map(Pilot.inbound_events(), &{humanize(&1), &1})}
          />
          <div class="sm:col-span-2">
            <.button type="submit">
              <.icon name="hero-plus" class="size-4" /> Log + recompute warmth
            </.button>
          </div>
        </.form>
      </div>

      <aside class="nerve-panel p-5">
        <p class="nerve-kicker">Last action</p>

        <p :if={@last} class="mt-3 text-sm leading-6 text-zinc-700">{@last}</p>

        <p :if={!@last} class="mt-3 text-sm leading-6 text-zinc-500">
          No event logged in this session yet.
        </p>
      </aside>
    </section>
    """
  end

  defp humanize(value), do: value |> String.replace("_", " ") |> String.capitalize()
end
