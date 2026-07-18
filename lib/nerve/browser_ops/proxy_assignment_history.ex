defmodule Nerve.LinkedIn.ProxyAssignmentHistory do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "proxy_assignment_history" do
    field :tenant_id, :binary_id
    field :linkedin_account_id, :binary_id
    field :provider_ref, :string
    field :credential_version, :integer
    field :status, :string
    field :replaced_assignment_id, :binary_id
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(history, attrs) do
    history
    |> cast(attrs, [
      :tenant_id,
      :linkedin_account_id,
      :provider_ref,
      :credential_version,
      :status,
      :replaced_assignment_id
    ])
    |> validate_required([
      :tenant_id,
      :linkedin_account_id,
      :provider_ref,
      :credential_version,
      :status
    ])
    |> validate_inclusion(:status, ~w(assigned replaced quarantined))
  end
end
