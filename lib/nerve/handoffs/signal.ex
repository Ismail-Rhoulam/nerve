defmodule Nerve.Handoffs.Signal do
  use Ecto.Schema
  import Ecto.Changeset

  @severities ~w(normal high urgent)
  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "handoff_signals" do
    field :tenant_id, :binary_id
    field :signal_key, :binary_id
    field :supersedes_id, :binary_id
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
      :signal_key,
      :supersedes_id,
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
    |> validate_conditions()
    |> validate_notification_policy()
    |> unique_constraint([:tenant_id, :name, :version])
    |> unique_constraint([:tenant_id, :signal_key, :version])
  end

  defp validate_conditions(changeset) do
    case get_field(changeset, :conditions) do
      conditions when is_map(conditions) ->
        allowed = MapSet.new(~w(phrases intents categories))
        keys = conditions |> Map.keys() |> Enum.map(&to_string/1)

        cond do
          Enum.any?(keys, &(not MapSet.member?(allowed, &1))) ->
            add_error(changeset, :conditions, "contains an unsupported condition")

          not Enum.all?(Map.values(conditions), &string_list?/1) ->
            add_error(changeset, :conditions, "values must be lists of non-empty strings")

          true ->
            changeset
        end

      _ ->
        add_error(changeset, :conditions, "must be a structured map")
    end
  end

  defp validate_notification_policy(changeset) do
    case get_field(changeset, :notification_policy) do
      %{"in_app" => true} = policy ->
        if Enum.all?(policy, fn {key, value} ->
             key in ~w(in_app email escalation_minutes) and
               (is_boolean(value) or (key == "escalation_minutes" and is_integer(value)))
           end) do
          changeset
        else
          add_error(changeset, :notification_policy, "contains invalid delivery settings")
        end

      _ ->
        add_error(changeset, :notification_policy, "must keep in-app delivery enabled")
    end
  end

  defp string_list?(values) when is_list(values),
    do: Enum.all?(values, &(is_binary(&1) and String.trim(&1) != ""))

  defp string_list?(_values), do: false
end
