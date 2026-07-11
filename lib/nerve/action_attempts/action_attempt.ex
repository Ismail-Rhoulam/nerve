defmodule Nerve.ActionAttempts.ActionAttempt do
  @moduledoc "A durable, idempotent record of one external LinkedIn mutation attempt."
  use Ecto.Schema
  import Ecto.Changeset

  @outcomes ~w(pending succeeded failed_safe outcome_unknown)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "action_attempts" do
    field :tenant_id, :binary_id
    field :linkedin_account_id, :binary_id
    field :campaign_id, :binary_id
    field :action_type, :string
    field :idempotency_key, :string
    field :outcome, :string, default: "pending"
    field :request_params, :map, default: %{}
    field :external_evidence, :map, default: %{}
    field :error_reason, :string
    field :dispatched_at, :utc_datetime_usec
    field :resolved_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def create_changeset(attempt, attrs) do
    attempt
    |> cast(attrs, [
      :tenant_id,
      :linkedin_account_id,
      :campaign_id,
      :action_type,
      :idempotency_key,
      :request_params
    ])
    |> validate_required([:tenant_id, :linkedin_account_id, :action_type, :idempotency_key])
    |> validate_length(:idempotency_key, min: 16, max: 255)
    |> unique_constraint([:linkedin_account_id, :idempotency_key])
    |> foreign_key_constraint(:linkedin_account_id,
      name: :action_attempts_linkedin_account_tenant_fkey
    )
    |> foreign_key_constraint(:campaign_id, name: :action_attempts_campaign_tenant_fkey)
  end

  def outcome_changeset(attempt, attrs) do
    attempt
    |> cast(attrs, [:outcome, :external_evidence, :error_reason, :dispatched_at, :resolved_at])
    |> validate_required([:outcome])
    |> validate_inclusion(:outcome, @outcomes)
  end
end
