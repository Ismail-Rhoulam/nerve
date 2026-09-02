defmodule Nerve.Events do
  @moduledoc """
  Plane B (Learning Plane) write/read seam. The public `append/1` is the ONLY way
  to emit an event: it assembles a PII-free record (HMAC refs, banded payload,
  score snapshots), screens it through `Nerve.PIIGate`, and only then writes via
  the private `Writer`. Callers in other contexts can reach neither the schema nor
  the Writer (boundary), so "no PII in the Learning Plane" is a compile-time fact.
  """
  use Boundary,
    deps: [Nerve, Nerve.Repo, Nerve.PIIGate, Nerve.Tenancy, Nerve.Notifications],
    exports: []

  alias Nerve.Events.{Event, Writer}
  alias Nerve.{Crypto, Notifications, PIIGate}
  alias Nerve.Tenancy.Tenant

  @typedoc """
  The fields a caller supplies. `tenant` is required (to derive tenant_ref).
  `payload` MUST already be banded/structured — the gate rejects raw numerics and
  free text. Scores are the snapshot AT TIME of the event.
  """
  @type attrs :: %{
          required(:tenant) => Tenant.t() | String.t(),
          required(:event_type) => String.t(),
          optional(:prospect_ref) => String.t() | nil,
          optional(:campaign_id) => String.t() | nil,
          optional(:variant_id) => String.t() | nil,
          optional(:payload) => map(),
          optional(:fit_score) => integer() | nil,
          optional(:warmth_score) => integer() | nil,
          optional(:occurred_at) => DateTime.t(),
          optional(:event_id) => Ecto.UUID.t()
        }

  @doc """
  Emits one Plane B event. Returns `{:ok, event}` on success, `{:error, {:pii_gate_reject, reason}}`
  if the gate blocks it (fail-closed), or `{:error, changeset}` on a DB validation error.
  """
  @spec append(attrs()) :: {:ok, Event.t()} | {:error, term()}
  def append(%{event_type: event_type} = attrs) do
    tenant_ref = resolve_tenant_ref(Map.fetch!(attrs, :tenant))
    payload = Map.get(attrs, :payload, %{})

    # The gate validates the variable, leak-prone part: event_type + payload.
    gate_record = Map.put(stringify_keys(payload), "event_type", event_type)

    case PIIGate.screen(event_type, gate_record) do
      {:ok, _safe} ->
        Writer.insert(%{
          event_id: Map.get(attrs, :event_id) || Ecto.UUID.generate(),
          occurred_at: Map.get(attrs, :occurred_at) || DateTime.utc_now(),
          tenant_ref: tenant_ref,
          prospect_ref: Map.get(attrs, :prospect_ref),
          event_type: event_type,
          campaign_ref: resolve_campaign_ref(Map.get(attrs, :campaign_id)),
          variant_id: Map.get(attrs, :variant_id),
          payload: payload,
          fit_score: Map.get(attrs, :fit_score),
          warmth_score: Map.get(attrs, :warmth_score)
        })

      {:reject, reason} ->
        notify_pii_rejection(Map.fetch!(attrs, :tenant), event_type, reason)
        {:error, {:pii_gate_reject, reason}}
    end
  end

  @doc "Read a prospect's event history (newest first). Read-only — Plane B is append-only."
  @spec history(String.t(), keyword()) :: [Event.t()]
  defdelegate history(prospect_ref, opts \\ []), to: Writer, as: :for_prospect

  @doc "Count events of a type for a tenant since `since` (funnel/pilot metrics)."
  @spec count_since(Tenant.t() | String.t(), String.t(), DateTime.t()) :: non_neg_integer()
  def count_since(tenant, event_type, since),
    do: Writer.count_since(resolve_tenant_ref(tenant), event_type, since)

  @doc "The closed event catalog (v0)."
  defdelegate event_types(), to: Event

  defp resolve_tenant_ref(%Tenant{} = tenant), do: Nerve.Tenancy.tenant_ref(tenant)
  defp resolve_tenant_ref(tenant_id) when is_binary(tenant_id), do: Crypto.tenant_ref(tenant_id)

  # campaign_id is a Plane A primary key — HMAC it so Plane B never carries a live
  # Plane A id that could re-link an anonymized event back to its campaign/tenant.
  defp resolve_campaign_ref(nil), do: nil

  defp resolve_campaign_ref(campaign_id) when is_binary(campaign_id),
    do: Crypto.campaign_ref(campaign_id)

  defp stringify_keys(map) do
    Map.new(map, fn {k, v} -> {to_string(k), v} end)
  end

  defp notify_pii_rejection(%Tenant{} = tenant, event_type, reason) do
    Notifications.alert(
      tenant,
      "pii_gate_rejection",
      %{event_type: event_type, reason: inspect(reason)},
      "pii-gate:#{event_type}:#{:erlang.phash2(reason)}"
    )
  end

  defp notify_pii_rejection(_tenant_id, _event_type, _reason), do: :ok
end
