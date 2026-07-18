defmodule Nerve.Suppressions.Suppression do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "prospect_suppressions" do
    field :tenant_id, :binary_id
    field :prospect_id, :binary_id
    field :scope, :string, default: "all_automation"
    field :reason, :string
    field :source_message_id, :binary_id
    field :matched_phrase, Nerve.EncryptedBinary, redact: true
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(suppression, attrs) do
    suppression
    |> cast(attrs, [
      :tenant_id,
      :prospect_id,
      :scope,
      :reason,
      :source_message_id,
      :matched_phrase
    ])
    |> validate_required([:tenant_id, :prospect_id, :scope, :reason])
    |> validate_inclusion(:scope, ~w(all_automation))
    |> validate_inclusion(:reason, ~w(opt_out abuse legal))
    |> unique_constraint([:tenant_id, :prospect_id, :scope])
  end
end
