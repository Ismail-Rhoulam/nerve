defmodule NerveWeb.EventLogLive do
  @moduledoc """
  Fast same-day inbound-event logging into the REAL event schema (.docs/07 evening
  step) — accepts, profile views, likes-back, replies. Recomputes warmth on submit.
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
  def handle_event("log", %{"prospect_id" => pid, "event_type" => type}, socket)
      when pid != "" do
    tenant = socket.assigns.current_tenant
    prospect = Prospects.get!(tenant, pid)

    case Pilot.log_inbound(tenant, prospect, type) do
      {:ok, %{prospect: updated, eligible: eligible}} ->
        msg =
          "Logged #{type} for #{updated.full_name || "prospect"} — warmth #{updated.warmth_score}" <>
            if eligible, do: " · now outreach-eligible 🎯", else: ""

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
      <:subtitle>Every event lands in the real schema — no spreadsheets (.docs/07).</:subtitle>
    </.header>

    <.form for={@form} phx-submit="log" class="mt-4 flex flex-wrap items-end gap-3">
      <.input
        field={@form[:prospect_id]}
        type="select"
        label="Prospect"
        prompt="Select…"
        options={Enum.map(@prospects, &{&1.full_name || &1.id, &1.id})}
      />
      <.input
        field={@form[:event_type]}
        type="select"
        label="Event"
        options={Enum.map(Pilot.inbound_events(), &{humanize(&1), &1})}
      />
      <.button type="submit">Log + recompute warmth</.button>
    </.form>

    <p :if={@last} class="mt-4 text-sm text-zinc-500">{@last}</p>
    """
  end

  defp humanize(s), do: s |> String.replace("_", " ") |> String.capitalize()
end
