defmodule Nerve.Notifications.Delivery do
  use Ecto.Schema
  import Ecto.Changeset

  @channels ~w(in_app email)
  @statuses ~w(pending delivered failed escalated)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "notification_deliveries" do
    field :tenant_id, :binary_id
    field :handoff_case_id, :binary_id
    field :kind, :string, default: "handoff"
    field :payload, :map, default: %{}
    field :idempotency_key, :string
    field :recipient_user_id, :binary_id
    field :recipient_address, Nerve.EncryptedBinary
    field :channel, :string
    field :status, :string, default: "pending"
    field :attempts, :integer, default: 0
    field :last_error, :string
    field :delivered_at, :utc_datetime_usec
    field :escalated_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(delivery, attrs) do
    delivery
    |> cast(attrs, [
      :tenant_id,
      :handoff_case_id,
      :kind,
      :payload,
      :idempotency_key,
      :recipient_user_id,
      :recipient_address,
      :channel,
      :status,
      :attempts,
      :last_error,
      :delivered_at,
      :escalated_at
    ])
    |> validate_required([:tenant_id, :recipient_user_id, :channel, :status, :kind, :payload])
    |> validate_inclusion(:channel, @channels)
    |> validate_inclusion(:status, @statuses)
    |> unique_constraint([:handoff_case_id, :recipient_user_id, :channel])
    |> unique_constraint([:tenant_id, :idempotency_key, :channel],
      name: :notification_deliveries_idempotency
    )
  end
end
