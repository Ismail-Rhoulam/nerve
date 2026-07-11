defmodule Nerve.Targeting.ICP do
  @moduledoc """
  An Ideal Customer Profile (private to `Nerve.Targeting`). Two halves:

    * `targeting` — the Fit filters: %{"titles" => [..], "seniority" => "manager",
      "company_size_bands" => [..], "industries" => [..], "geos" => [..],
      "languages" => [..]}
    * `signals` — where to FIND people: %{"post_urls" => [..], "account_urls" => [..],
      "topics" => [..], "intent_triggers" => [..]}

  Plane A, RLS-scoped. `sourcing_session_id` is the separate sourcing identity.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(active paused)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "icps" do
    field :tenant_id, :binary_id
    field :name, :string
    field :status, :string, default: "active"
    field :profile_id, :binary_id
    field :version, :integer, default: 1
    field :active, :boolean, default: true
    field :targeting, :map, default: %{}
    field :signals, :map, default: %{}
    field :fit_weights, :map, default: %{}
    field :fit_threshold, :integer, default: 70
    field :exclusions, :map, default: %{}
    field :daily_source_cap, :integer, default: 25
    field :sourcing_session_id, :string
    field :last_sourced_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @doc false
  def changeset(icp, attrs) do
    icp
    |> cast(attrs, [
      :tenant_id,
      :name,
      :status,
      :profile_id,
      :version,
      :active,
      :targeting,
      :signals,
      :fit_weights,
      :fit_threshold,
      :exclusions,
      :daily_source_cap,
      :sourcing_session_id
    ])
    |> validate_required([:tenant_id, :name])
    |> validate_inclusion(:status, @statuses)
    |> validate_number(:version, greater_than: 0)
    |> validate_number(:fit_threshold, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> validate_weights()
    |> validate_number(:daily_source_cap, greater_than: 0, less_than_or_equal_to: 200)
    |> validate_has_signal_source()
  end

  # An ICP with no signal sources can't discover anyone — fail loud at creation.
  defp validate_has_signal_source(changeset) do
    signals = get_field(changeset, :signals) || %{}
    sources = ~w(post_urls account_urls topics)
    any? = Enum.any?(sources, fn k -> is_list(signals[k]) and signals[k] != [] end)

    if any?,
      do: changeset,
      else:
        add_error(
          changeset,
          :signals,
          "needs at least one source (post_urls, account_urls, or topics)"
        )
  end

  defp validate_weights(changeset) do
    allowed =
      ~w(role_match company_size_in_band industry_match geo_lang_match seniority activity_level intent_signals)

    weights = get_field(changeset, :fit_weights) || %{}

    Enum.reduce(weights, changeset, fn {key, value}, acc ->
      if key in allowed and is_integer(value) and value >= 0 and value <= 100,
        do: acc,
        else: add_error(acc, :fit_weights, "contains an invalid signal or weight")
    end)
  end
end
