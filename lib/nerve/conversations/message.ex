defmodule Nerve.Conversations.Message do
  use Ecto.Schema
  import Ecto.Changeset

  @directions ~w(inbound outbound)
  @statuses ~w(received pending sent failed outcome_unknown)
  @processing_states ~w(stored automation_halted reply_event_recorded warmth_scored effects_applied completed)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "messages" do
    field :tenant_id, :binary_id
    field :conversation_id, :binary_id
    field :direction, :string
    field :body, Nerve.EncryptedBinary, redact: true
    field :external_ref, :string
    field :dedup_key, :string
    field :status, :string, default: "received"
    field :processing_state, :string, default: "stored"
    field :processing_result, :string
    field :processing_error, :string
    field :processing_attempts, :integer, default: 0
    field :processed_at, :utc_datetime_usec
    field :occurred_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(message, attrs) do
    message
    |> cast(attrs, [
      :tenant_id,
      :conversation_id,
      :direction,
      :body,
      :external_ref,
      :dedup_key,
      :status,
      :processing_state,
      :processing_result,
      :processing_error,
      :processing_attempts,
      :processed_at,
      :occurred_at
    ])
    |> validate_required([
      :tenant_id,
      :conversation_id,
      :direction,
      :body,
      :dedup_key,
      :status,
      :occurred_at
    ])
    |> validate_inclusion(:direction, @directions)
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:processing_state, @processing_states)
    |> validate_number(:processing_attempts, greater_than_or_equal_to: 0)
    |> unique_constraint([:tenant_id, :dedup_key])
  end

  def processing_changeset(message, attrs) do
    message
    |> cast(attrs, [
      :processing_state,
      :processing_result,
      :processing_error,
      :processing_attempts,
      :processed_at
    ])
    |> validate_inclusion(:processing_state, @processing_states)
    |> validate_number(:processing_attempts, greater_than_or_equal_to: 0)
  end
end
