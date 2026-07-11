defmodule Nerve.Tenancy.Tenant do
  @moduledoc """
  The tenant registry row. This table is ALSO the cell-routing table (.docs/06):
  `cell_id` + `db_dsn` resolve which Postgres cell a tenant's data lives on. It is
  a global system table keyed by `id` (not `tenant_id`), so it is deliberately NOT
  RLS-isolated — routing must be resolvable before any tenant context is set.

  `tenant_secret` (the per-tenant HMAC key behind every `prospect_ref`) is the one
  sensitive column here; it is encrypted at rest via Cloak and never leaves the
  Tenancy context.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @data_sharing_tiers [:none, :anonymized_benchmarks, :full_optimization]
  @statuses [:active, :paused, :suspended]
  @crm_providers ~w(mock hubspot)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "tenants" do
    field :name, :string
    field :slug, :string
    field :timezone, :string, default: "Etc/UTC"

    field :data_sharing_tier, Ecto.Enum,
      values: @data_sharing_tiers,
      default: :anonymized_benchmarks

    field :status, Ecto.Enum, values: @statuses, default: :active
    field :warmup_started_on, :date
    # Cell routing (.docs/06): null db_dsn => the default box. Present even while
    # every tenant points at the same cell, so growth is mechanical, not a rewrite.
    field :cell_id, :string, default: "cell_0"
    field :db_dsn, :string
    # Per-tenant HMAC key for prospect_ref; encrypted at rest, never logged.
    field :tenant_secret, Nerve.EncryptedBinary, redact: true
    field :retention_months, :integer, default: 24
    field :crm_provider, :string
    field :crm_api_base, :string
    field :crm_api_token, Nerve.EncryptedBinary, redact: true
    field :crm_configured_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @doc false
  def changeset(tenant, attrs) do
    tenant
    |> cast(attrs, [
      :name,
      :slug,
      :timezone,
      :data_sharing_tier,
      :status,
      :warmup_started_on,
      :cell_id,
      :db_dsn,
      :tenant_secret,
      :retention_months,
      :crm_provider,
      :crm_api_base,
      :crm_api_token,
      :crm_configured_at
    ])
    |> validate_required([:name, :slug, :timezone, :tenant_secret, :cell_id])
    |> update_change(:slug, &String.downcase/1)
    |> validate_format(:slug, ~r/\A[a-z0-9-]+\z/,
      message: "lowercase letters, numbers, and dashes only"
    )
    |> validate_timezone()
    |> unique_constraint(:slug)
  end

  @doc false
  def crm_settings_changeset(tenant, attrs) do
    tenant
    |> cast(attrs, [:crm_provider, :crm_api_base, :crm_api_token])
    |> update_change(:crm_provider, &normalize_provider/1)
    |> update_change(:crm_api_base, &blank_to_nil/1)
    |> update_change(:crm_api_token, &blank_to_nil/1)
    |> validate_required([:crm_provider])
    |> validate_inclusion(:crm_provider, @crm_providers)
    |> validate_length(:crm_api_base, max: 240)
    |> validate_length(:crm_api_token, max: 500)
    |> maybe_clear_mock_settings()
    |> put_change(:crm_configured_at, DateTime.utc_now())
  end

  defp validate_timezone(changeset) do
    validate_change(changeset, :timezone, fn :timezone, tz ->
      case DateTime.now(tz, Tz.TimeZoneDatabase) do
        {:ok, _} -> []
        _ -> [timezone: "is not a valid IANA timezone"]
      end
    end)
  end

  defp maybe_clear_mock_settings(changeset) do
    if get_field(changeset, :crm_provider) == "mock" do
      changeset
      |> put_change(:crm_api_base, nil)
      |> put_change(:crm_api_token, nil)
    else
      changeset
    end
  end

  defp normalize_provider(provider) do
    provider
    |> to_string()
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "_")
    |> String.trim("_")
  end

  defp blank_to_nil(value) when is_binary(value) do
    value
    |> String.trim()
    |> case do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(value), do: value
end
