defmodule Nerve.ActionAttempts.ActionAttempt do
  @moduledoc "A durable, idempotent record of one external LinkedIn mutation attempt."
  use Ecto.Schema
  import Ecto.Changeset

  @outcomes ~w(reserved dispatched succeeded failed_safe outcome_unknown)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "action_attempts" do
    field :tenant_id, :binary_id
    field :linkedin_account_id, :binary_id
    field :campaign_id, :binary_id
    field :prospect_id, :binary_id
    field :action_type, :string
    field :idempotency_key, :string
    field :outcome, :string, default: "reserved"
    field :request_params, :map, default: %{}
    field :authorization_snapshot, :map, default: %{}
    field :external_evidence, :map, default: %{}
    field :error_reason, :string
    field :workflow_lock_version, :integer
    field :campaign_version, :integer
    field :prospect_version, :integer
    field :connection_version, :integer
    field :approval_draft_id, :binary_id
    field :approval_version, :integer
    field :reserved_at, :utc_datetime_usec
    field :dispatched_at, :utc_datetime_usec
    field :authorized_at, :utc_datetime_usec
    field :resolved_at, :utc_datetime_usec
    field :execute_before, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def create_changeset(attempt, attrs) do
    attempt
    |> cast(attrs, [
      :tenant_id,
      :linkedin_account_id,
      :campaign_id,
      :prospect_id,
      :action_type,
      :idempotency_key,
      :request_params,
      :authorization_snapshot,
      :workflow_lock_version,
      :campaign_version,
      :prospect_version,
      :connection_version,
      :approval_draft_id,
      :approval_version,
      :execute_before
    ])
    |> validate_required([:tenant_id, :linkedin_account_id, :action_type, :idempotency_key])
    |> validate_length(:idempotency_key, min: 16, max: 255)
    |> put_change(:outcome, "reserved")
    |> put_change(:reserved_at, DateTime.utc_now())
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

  def dispatch_changeset(%__MODULE__{outcome: "reserved"} = attempt) do
    change(attempt, outcome: "dispatched", dispatched_at: DateTime.utc_now())
  end

  def dispatch_changeset(%__MODULE__{} = attempt) do
    attempt
    |> change()
    |> add_error(:outcome, "only a reserved attempt can be dispatched")
  end

  def authorization_changeset(%__MODULE__{outcome: "dispatched", authorized_at: nil} = attempt) do
    change(attempt, authorized_at: DateTime.utc_now())
  end

  def authorization_changeset(%__MODULE__{} = attempt) do
    attempt
    |> change()
    |> add_error(:authorized_at, "mutation authorization is no longer available")
  end
end
