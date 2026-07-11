defmodule Nerve.Events.Event do
  @moduledoc """
  Plane B event row (private to `Nerve.Events`). PII-free by construction: only
  HMAC refs, a closed `event_type`, banded/structured `payload`, and score
  snapshots. Append-only — there is no update changeset, by design.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @event_types ~w(
    suspect_imported prospect_discovered fit_scored fit_qualified fit_disqualified
    warming_started followed post_liked comment_drafted comment_approved
    comment_posted comment_received_reply comment_reply_received connection_sent
    connection_accepted profile_view_received content_reaction_received warmth_scored
    warmth_threshold_crossed message_generated message_sent followup_sent message_replied
    reply_classified handoff_signal_detected handoff_created handoff_acknowledged
    handoff_resolved automation_paused automation_resumed opt_out sql_handoff
    meeting_booked deal_won deal_lost account_warning account_restricted
  )

  @primary_key false
  schema "events" do
    field :event_id, :binary_id
    field :occurred_at, :utc_datetime_usec
    field :tenant_ref, :string
    field :prospect_ref, :string
    field :event_type, :string
    field :campaign_ref, :string
    field :variant_id, :binary_id
    field :payload, :map, default: %{}
    field :fit_score, :integer
    field :warmth_score, :integer
  end

  @doc "Catalog of permitted event types (v0). Mirror of the DB CHECK + gate allow-list."
  def event_types, do: @event_types

  @doc false
  def insert_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [
      :event_id,
      :occurred_at,
      :tenant_ref,
      :prospect_ref,
      :event_type,
      :campaign_ref,
      :variant_id,
      :payload,
      :fit_score,
      :warmth_score
    ])
    |> validate_required([:event_id, :occurred_at, :tenant_ref, :event_type, :payload])
    |> validate_inclusion(:event_type, @event_types)
    |> validate_number(:fit_score, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> validate_number(:warmth_score, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
  end
end
