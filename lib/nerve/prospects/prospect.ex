defmodule Nerve.Prospects.Prospect do
  @moduledoc """
  Plane A identity record (private to `Nerve.Prospects`). PII columns are encrypted
  at rest via Cloak. `prospect_ref` is the only field that ever crosses into Plane B.
  Access is always RLS-scoped to the current tenant.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(suspect qualified engaging warm sql frozen discarded)
  @bands ~w(priority standard discard)
  @crm_sync_statuses ~w(not_started pending synced failed)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "prospects" do
    field :tenant_id, :binary_id

    # PII / PII-adjacent — encrypted at rest.
    field :full_name, Nerve.EncryptedBinary, redact: true
    field :linkedin_url, Nerve.EncryptedBinary, redact: true
    field :email, Nerve.EncryptedBinary, redact: true
    field :company_name, Nerve.EncryptedBinary, redact: true
    field :title, Nerve.EncryptedBinary, redact: true
    field :engagement_post_url, Nerve.EncryptedBinary, redact: true
    field :engagement_post_source, :string
    field :engagement_post_observed_at, :utc_datetime_usec

    field :external_crm_ref, :string
    field :crm_system, :string, default: "unspecified"
    field :crm_sync_status, :string, default: "not_started"
    field :crm_sync_error, :string
    field :crm_synced_at, :utc_datetime_usec
    field :prospect_ref, :string

    field :fit_features, :map, default: %{}
    field :fit_score, :integer
    field :fit_band, :string
    field :warmth_score, :integer, default: 0
    field :status, :string, default: "suspect"
    field :connected, :boolean, default: false
    field :connection_sent_at, :utc_datetime_usec
    field :last_event_at, :utc_datetime_usec
    field :imported_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def statuses, do: @statuses

  @doc false
  def import_changeset(prospect, attrs) do
    prospect
    |> cast(attrs, [
      :tenant_id,
      :full_name,
      :linkedin_url,
      :email,
      :company_name,
      :title,
      :engagement_post_url,
      :engagement_post_source,
      :engagement_post_observed_at,
      :external_crm_ref,
      :crm_system,
      :crm_sync_status,
      :crm_sync_error,
      :crm_synced_at,
      :prospect_ref,
      :fit_features,
      :imported_at
    ])
    |> validate_required([:tenant_id, :linkedin_url, :prospect_ref])
    |> unique_constraint(:prospect_ref)
  end

  @doc false
  def score_changeset(prospect, attrs) do
    prospect
    |> cast(attrs, [:fit_score, :fit_band, :warmth_score, :last_event_at])
    |> validate_inclusion(:fit_band, @bands)
    |> validate_number(:fit_score, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> validate_number(:warmth_score, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
  end

  @doc false
  def lifecycle_changeset(prospect, attrs) do
    prospect
    |> cast(attrs, [:status, :connected, :connection_sent_at, :last_event_at])
    |> validate_inclusion(:status, @statuses)
  end

  @doc false
  def crm_handoff_changeset(prospect, attrs) do
    prospect
    |> cast(attrs, [
      :status,
      :external_crm_ref,
      :crm_system,
      :crm_sync_status,
      :crm_sync_error,
      :crm_synced_at,
      :last_event_at
    ])
    |> validate_required([:status, :last_event_at])
    |> validate_inclusion(:status, ["sql"])
    |> validate_inclusion(:crm_sync_status, @crm_sync_statuses)
    |> validate_length(:external_crm_ref, max: 160)
    |> validate_length(:crm_system, max: 80)
    |> validate_length(:crm_sync_error, max: 240)
  end

  @doc false
  def crm_sync_changeset(prospect, attrs) do
    prospect
    |> cast(attrs, [
      :external_crm_ref,
      :crm_system,
      :crm_sync_status,
      :crm_sync_error,
      :crm_synced_at,
      :last_event_at
    ])
    |> validate_required([:crm_system, :crm_sync_status, :last_event_at])
    |> validate_inclusion(:crm_sync_status, @crm_sync_statuses)
    |> validate_length(:external_crm_ref, max: 160)
    |> validate_length(:crm_system, max: 80)
    |> validate_length(:crm_sync_error, max: 240)
  end
end
