defmodule Nerve.Prospects.Intelligence do
  @moduledoc "A provenance-backed prospect fact stored in tenant-scoped Plane A."
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "prospect_intelligence" do
    field :tenant_id, :binary_id
    field :prospect_id, :binary_id
    field :fact_type, :string
    field :fact_data, :map, default: %{}
    field :source_type, :string
    field :source_url, Nerve.EncryptedBinary, redact: true
    field :captured_at, :utc_datetime_usec
    field :fresh_until, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(fact, attrs) do
    fact
    |> cast(attrs, [
      :tenant_id,
      :prospect_id,
      :fact_type,
      :fact_data,
      :source_type,
      :source_url,
      :captured_at,
      :fresh_until
    ])
    |> validate_required([:tenant_id, :prospect_id, :fact_type, :source_type, :captured_at])
  end
end
