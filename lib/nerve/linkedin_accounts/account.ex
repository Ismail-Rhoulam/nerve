defmodule Nerve.LinkedInAccounts.Account do
  @moduledoc "One real LinkedIn identity: session, proxy, quota, health, and warm-up boundary."
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(active paused reauth_required suspended)
  @health_statuses ~w(ok expired challenged unknown)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "linkedin_accounts" do
    field :tenant_id, :binary_id
    field :user_id, :binary_id
    field :label, :string
    field :session_key, :string
    field :status, :string, default: "active"
    field :health_status, :string, default: "unknown"
    field :pause_reason, :string
    field :timezone, :string
    field :warmup_started_on, :date
    field :is_default, :boolean, default: false
    field :last_health_at, :utc_datetime_usec
    field :last_reauth_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(account, attrs) do
    account
    |> cast(attrs, [
      :tenant_id,
      :user_id,
      :label,
      :session_key,
      :status,
      :health_status,
      :pause_reason,
      :timezone,
      :warmup_started_on,
      :is_default,
      :last_health_at,
      :last_reauth_at
    ])
    |> validate_required([:tenant_id, :label, :session_key, :status, :health_status])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:health_status, @health_statuses)
    |> unique_constraint(:session_key, name: :linkedin_accounts_tenant_id_session_key_index)
    |> unique_constraint(:is_default, name: :linkedin_accounts_one_default_per_tenant_index)
  end

  def pause_changeset(account, reason, health_status \\ "unknown") do
    account
    |> change(
      status: "paused",
      health_status: health_status,
      pause_reason: to_string(reason),
      last_health_at: DateTime.utc_now()
    )
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:health_status, @health_statuses)
  end

  def reactivate_changeset(account) do
    account
    |> change(status: "active", pause_reason: nil, health_status: "unknown")
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:health_status, @health_statuses)
  end

  def reauth_required_changeset(account, health_status \\ "expired") do
    account
    |> change(
      status: "reauth_required",
      health_status: health_status,
      pause_reason: "reauth_required",
      last_health_at: DateTime.utc_now()
    )
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:health_status, @health_statuses)
  end
end
