defmodule Nerve.BrowserOps do
  @moduledoc """
  Dispatch of atomic LinkedIn actions to the Node Playwright worker pool (.docs/02).
  All decisions stay in Elixir; the worker is thin. This module:

    * resolves the tenant's pinned proxy (ProxyControl) and meters usage;
    * sends ONE atomic action and frees the slot;
    * routes an expired/challenged session to re-auth (never acts on a dead session);
    * emits the corresponding OUTBOUND event (tagged so it never inflates warmth);
    * exposes the two shift-manager telemetry numbers (queue depth, slot utilization).
  """
  use Boundary, deps: [Nerve, Nerve.Repo, Nerve.Tenancy, Nerve.Events, Nerve.Prospects], exports: []

  require Logger
  alias Nerve.Events
  alias Nerve.Tenancy.Tenant
  alias Nerve.Prospects.Prospect
  alias Nerve.BrowserOps.{Client, ProxyControl}

  # Action → its catalog-valid OUTBOUND event (profile_view has no catalog event).
  # Comments and messages are deliberately ABSENT: `comment_posted` / `message_sent`
  # are emitted only by `Outreach.mark_dispatched/2` AFTER the human approval gate —
  # never from a bare action dispatch. So even a future stage that asked BrowserOps
  # to "comment" could not post one without an approved draft.
  @action_events %{
    "follow" => "followed",
    "like" => "post_liked",
    "connection_request" => "connection_sent"
  }

  @doc """
  Dispatches one atomic action for `prospect`. Returns `{:ok, :done}`,
  `{:error, {:reauth_required, health}}` (session dead — route to re-auth, NOT a
  failed action), or `{:error, reason}` (transport/502 — let Oban retry).
  """
  @spec dispatch(Tenant.t(), Prospect.t(), atom() | String.t(), map(), keyword()) ::
          {:ok, :done} | {:error, term()}
  def dispatch(%Tenant{} = tenant, %Prospect{} = prospect, action, params \\ %{}, opts \\ []) do
    action = to_string(action)
    proxy_url = ProxyControl.endpoint_for(tenant)
    dry_run = Keyword.get(opts, :dry_run, false)

    case Client.execute(action, tenant.id, stringify(params), proxy_url, dry_run) do
      {:ok, %{"ok" => true, "session_health" => "ok"}} ->
        ProxyControl.meter(tenant)
        emit_action_event(tenant, prospect, action)
        {:ok, :done}

      {:ok, %{"ok" => false, "reauth_required" => true} = body} ->
        {:error, {:reauth_required, body["session_health"]}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Periodic measurement: polls the pool and emits the queue-depth/utilization telemetry."
  def emit_pool_telemetry do
    case Client.metrics() do
      {:ok, %{"queue_depth" => q, "slot_utilization" => u}} ->
        :telemetry.execute([:nerve, :browser_pool], %{queue_depth: q, slot_utilization: u}, %{})

      _ ->
        :ok
    end
  rescue
    # A pool hiccup (or no pool yet) must never crash the telemetry poller.
    _ -> :ok
  end

  defp emit_action_event(tenant, prospect, action) do
    case Map.get(@action_events, action) do
      nil ->
        :ok

      event_type ->
        Events.append(%{
          tenant: tenant,
          prospect_ref: prospect.prospect_ref,
          event_type: event_type,
          payload: %{"direction" => "outbound"},
          fit_score: prospect.fit_score,
          warmth_score: prospect.warmth_score
        })
    end
  end

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
