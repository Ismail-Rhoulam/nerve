defmodule Nerve.LinkedIn.ProxyAssignment do
  @moduledoc "Dedicated, verified proxy identity for one LinkedIn account."
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:linkedin_account_id, :binary_id, autogenerate: false}
  schema "proxy_assignments" do
    field :tenant_id, :binary_id
    field :proxy_url, Nerve.EncryptedBinary, redact: true
    field :provider_ref, :string
    field :status, :string, default: "active"
    field :request_count, :integer, default: 0
    field :last_used_at, :utc_datetime_usec
    field :verified_egress_ip, :string
    field :verified_fingerprint, :string
    field :verified_timezone, :string
    field :verified_country, :string
    field :verified_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(assignment, attrs) do
    assignment
    |> cast(attrs, [
      :tenant_id,
      :linkedin_account_id,
      :proxy_url,
      :provider_ref,
      :status,
      :request_count,
      :last_used_at,
      :verified_egress_ip,
      :verified_fingerprint,
      :verified_timezone,
      :verified_country,
      :verified_at
    ])
    |> validate_required([:tenant_id, :linkedin_account_id, :proxy_url])
    |> validate_inclusion(:status, ~w(active provisioning failed))
    |> validate_length(:verified_fingerprint, is: 64)
  end
end
