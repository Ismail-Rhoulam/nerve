defmodule Nerve.Handoffs.Signal do
  use Ecto.Schema
  import Ecto.Changeset

  @severities ~w(normal high urgent)
  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "handoff_signals" do
    field :tenant_id, :binary_id
    field :name, :string
    field :description, :string
    field :examples, {:array, :string}, default: []
    field :conditions, :map, default: %{}
    field :confidence_threshold, :float, default: 0.8
    field :severity, :string, default: "normal"
    field :assignee_user_id, :binary_id
    field :notification_policy, :map, default: %{"in_app" => true, "email" => true}
    field :active, :boolean, default: true
    field :version, :integer, default: 1
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(signal, attrs) do
    signal
    |> cast(attrs, [
      :tenant_id,
      :name,
      :description,
      :examples,
      :conditions,
      :confidence_threshold,
      :severity,
      :assignee_user_id,
      :notification_policy,
      :active,
      :version
    ])
    |> validate_required([:tenant_id, :name, :description, :assignee_user_id, :version])
    |> validate_inclusion(:severity, @severities)
    |> validate_number(:confidence_threshold,
      greater_than_or_equal_to: 0.0,
      less_than_or_equal_to: 1.0
    )
    |> validate_number(:version, greater_than: 0)
    |> unique_constraint([:tenant_id, :name, :version])
  end
end
