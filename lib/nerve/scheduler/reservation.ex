defmodule Nerve.Scheduler.Reservation do
  @moduledoc "Durable PostgreSQL reservation for one LinkedIn action budget slot."
  use Ecto.Schema
  import Ecto.Changeset

  @states ~w(reserved consumed released outcome_unknown)

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "linkedin_action_reservations" do
    field :tenant_id, :binary_id
    field :linkedin_account_id, :binary_id
    field :action_attempt_id, :binary_id
    field :action_type, :string
    field :day, :date
    field :week_start, :date
    field :state, :string, default: "reserved"
    field :expires_at, :utc_datetime_usec
    field :released_at, :utc_datetime_usec
    field :consumed_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(reservation, attrs) do
    reservation
    |> cast(attrs, [
      :id,
      :tenant_id,
      :linkedin_account_id,
      :action_attempt_id,
      :action_type,
      :day,
      :week_start,
      :state,
      :expires_at,
      :released_at,
      :consumed_at
    ])
    |> validate_required([
      :tenant_id,
      :linkedin_account_id,
      :action_type,
      :day,
      :week_start,
      :expires_at
    ])
    |> validate_inclusion(:state, @states)
    |> unique_constraint(:action_attempt_id)
  end
end
