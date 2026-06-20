defmodule Nerve.BrowserOps.Assignment do
  @moduledoc "Per-tenant proxy assignment (private to BrowserOps). Endpoint encrypted at rest."
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:tenant_id, :binary_id, autogenerate: false}
  schema "proxy_assignments" do
    field :proxy_url, Nerve.EncryptedBinary, redact: true
    field :provider_ref, :string
    field :status, :string, default: "active"
    field :request_count, :integer, default: 0
    field :last_used_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(assignment, attrs) do
    assignment
    |> cast(attrs, [:tenant_id, :proxy_url, :provider_ref, :status, :request_count, :last_used_at])
    |> validate_required([:tenant_id, :proxy_url])
    |> validate_inclusion(:status, ~w(active provisioning failed))
  end
end
