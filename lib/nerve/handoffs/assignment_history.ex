defmodule Nerve.Handoffs.AssignmentHistory do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "handoff_assignment_history" do
    field :tenant_id, :binary_id
    field :handoff_case_id, :binary_id
    field :from_user_id, :binary_id
    field :to_user_id, :binary_id
    field :changed_by_user_id, :binary_id
    field :reason, :string
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(history, attrs) do
    history
    |> cast(attrs, [
      :tenant_id,
      :handoff_case_id,
      :from_user_id,
      :to_user_id,
      :changed_by_user_id,
      :reason
    ])
    |> validate_required([:tenant_id, :handoff_case_id, :to_user_id, :reason])
  end
end
