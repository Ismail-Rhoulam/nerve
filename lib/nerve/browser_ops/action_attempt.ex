defmodule Nerve.BrowserOps.ActionAttempt do
  @moduledoc "Durable idempotency and reconciliation record for one browser action attempt."
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(pending done failed_safe outcome_unknown)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "browser_action_attempts" do
    field :tenant_id, :binary_id
    field :linkedin_account_id, :binary_id
    field :prospect_id, :binary_id
    field :action, :string
    field :status, :string, default: "pending"
    field :request_params, :map, default: %{}
    field :response, :map, default: %{}
    field :error, :string

    timestamps(type: :utc_datetime_usec)
  end

  def create_changeset(attempt, attrs) do
    attempt
    |> cast(attrs, [
      :tenant_id,
      :linkedin_account_id,
      :prospect_id,
      :action,
      :status,
      :request_params
    ])
    |> validate_required([:tenant_id, :linkedin_account_id, :prospect_id, :action, :status])
    |> validate_inclusion(:status, @statuses)
  end

  def status_changeset(attempt, attrs) do
    attempt
    |> cast(attrs, [:status, :response, :error])
    |> validate_required([:status])
    |> validate_inclusion(:status, @statuses)
    |> validate_length(:error, max: 500)
  end
end
