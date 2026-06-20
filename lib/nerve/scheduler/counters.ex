defmodule Nerve.Scheduler.Counters do
  @moduledoc "Persisted per-tenant action counters (private to the Scheduler context)."
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:tenant_id, :binary_id, autogenerate: false}
  schema "action_counters" do
    field :day, :date
    field :daily_count, :integer, default: 0
    field :week_start, :date
    field :weekly_conn_count, :integer, default: 0
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(counters, attrs) do
    counters
    |> cast(attrs, [:tenant_id, :day, :daily_count, :week_start, :weekly_conn_count])
    |> validate_required([:tenant_id])
  end
end
