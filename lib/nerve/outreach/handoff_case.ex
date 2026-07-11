defmodule Nerve.Outreach.HandoffCase do
  @moduledoc "Durable automation-to-human ownership transfer for an inbound reply."
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(open acknowledged resolved frozen)
  @classes ~w(buying_intent positive neutral negative)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "handoff_cases" do
    field :tenant_id, :binary_id
    field :prospect_id, :binary_id
    field :draft_id, :binary_id
    field :owner_id, :binary_id
    field :assignee_id, :binary_id
    field :status, :string, default: "open"
    field :signal, :string
    field :classification, :string
    field :reply_body, Nerve.EncryptedBinary, redact: true
    field :opened_at, :utc_datetime_usec
    field :acknowledged_at, :utc_datetime_usec
    field :resolved_at, :utc_datetime_usec
    field :resolution, :string

    timestamps(type: :utc_datetime_usec)
  end

  def create_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [
      :tenant_id,
      :prospect_id,
      :draft_id,
      :owner_id,
      :assignee_id,
      :status,
      :signal,
      :classification,
      :reply_body,
      :opened_at
    ])
    |> validate_required([
      :tenant_id,
      :prospect_id,
      :status,
      :signal,
      :classification,
      :opened_at
    ])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:classification, @classes)
  end

  def resolve_changeset(case, attrs) do
    case
    |> cast(attrs, [:status, :resolution, :resolved_at])
    |> validate_required([:status, :resolution, :resolved_at])
    |> validate_inclusion(:status, ["resolved", "frozen"])
    |> validate_length(:resolution, max: 240)
  end
end
