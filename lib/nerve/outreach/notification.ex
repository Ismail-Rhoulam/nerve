defmodule Nerve.Outreach.Notification do
  @moduledoc "In-app notification for handoff ownership changes."
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(unread read)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "notifications" do
    field :tenant_id, :binary_id
    field :user_id, :binary_id
    field :handoff_case_id, :binary_id
    field :kind, :string
    field :status, :string, default: "unread"
    field :payload, :map, default: %{}
    field :read_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def create_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:tenant_id, :user_id, :handoff_case_id, :kind, :status, :payload])
    |> validate_required([:tenant_id, :user_id, :kind, :status])
    |> validate_inclusion(:status, @statuses)
  end
end
