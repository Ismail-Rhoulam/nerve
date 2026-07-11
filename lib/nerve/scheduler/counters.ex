defmodule Nerve.Scheduler.Counters do
  @moduledoc "Persisted per-LinkedIn-account action counters (private to Scheduler)."
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:linkedin_account_id, :binary_id, autogenerate: false}
  schema "action_counters" do
    field :tenant_id, :binary_id
    field :day, :date
    field :daily_count, :integer, default: 0
    field :week_start, :date
    field :weekly_conn_count, :integer, default: 0
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(counters, attrs) do
    counters
    |> cast(attrs, [
      :linkedin_account_id,
      :tenant_id,
      :day,
      :daily_count,
      :week_start,
      :weekly_conn_count
    ])
    |> validate_required([:linkedin_account_id, :tenant_id])
  end
end
