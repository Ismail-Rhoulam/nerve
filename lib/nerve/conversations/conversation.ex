defmodule Nerve.Conversations.Conversation do
  use Ecto.Schema
  import Ecto.Changeset

  @owners ~w(automation human)
  @statuses ~w(active handed_off frozen completed suppressed)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "conversations" do
    field :tenant_id, :binary_id
    field :prospect_id, :binary_id
    field :campaign_id, :binary_id
    field :linkedin_account_id, :binary_id
    field :owner_type, :string, default: "automation"
    field :owner_user_id, :binary_id
    field :status, :string, default: "active"
    field :last_inbound_at, :utc_datetime_usec
    field :last_outbound_at, :utc_datetime_usec
    field :lock_version, :integer, default: 1
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(conversation, attrs) do
    conversation
    |> cast(attrs, [
      :tenant_id,
      :prospect_id,
      :campaign_id,
      :linkedin_account_id,
      :owner_type,
      :owner_user_id,
      :status,
      :last_inbound_at,
      :last_outbound_at
    ])
    |> validate_required([:tenant_id, :prospect_id, :owner_type, :status])
    |> validate_inclusion(:owner_type, @owners)
    |> validate_inclusion(:status, @statuses)
    |> validate_owner()
    |> optimistic_lock(:lock_version)
  end

  defp validate_owner(changeset) do
    case {get_field(changeset, :owner_type), get_field(changeset, :owner_user_id)} do
      {"human", nil} ->
        add_error(changeset, :owner_user_id, "is required for human ownership")

      {"automation", user_id} when not is_nil(user_id) ->
        add_error(changeset, :owner_user_id, "must be empty for automation ownership")

      _ ->
        changeset
    end
  end
end
