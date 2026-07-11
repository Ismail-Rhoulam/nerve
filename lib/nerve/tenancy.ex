defmodule Nerve.Tenancy do
  @moduledoc """
  Tenant registry + cell routing + tenant-context entry point.

  Public seam:
    * `resolve_route/1` — tenant → `{cell_id, db_dsn}` (the .docs/06 routing-table
      lookup the app performs on every request; today every tenant points at the
      same box, but the indirection exists so growth is mechanical).
    * `with_tenant/2` — run work inside the forced-RLS tenant context.
    * `prospect_ref/2` — derive a prospect's Plane B ref from this tenant's secret
      (the secret never leaves this context).
  """
  use Boundary, deps: [Nerve, Nerve.Repo], exports: [Tenant]

  import Ecto.Query
  alias Nerve.{Crypto, Repo}
  alias Nerve.Tenancy.Tenant

  @spec list_active() :: [Tenant.t()]
  def list_active do
    Repo.all(from t in Tenant, where: t.status == :active, order_by: t.name)
  end

  @spec get_tenant!(Ecto.UUID.t()) :: Tenant.t()
  def get_tenant!(id), do: Repo.get!(Tenant, id)

  @spec fetch_tenant(Ecto.UUID.t()) :: {:ok, Tenant.t()} | :error
  def fetch_tenant(id) do
    case Repo.get(Tenant, id) do
      nil -> :error
      tenant -> {:ok, tenant}
    end
  end

  @spec get_by_slug(String.t()) :: Tenant.t() | nil
  def get_by_slug(slug), do: Repo.get_by(Tenant, slug: String.downcase(slug))

  @doc "Creates a tenant, minting a fresh per-tenant HMAC secret if none supplied."
  @spec create_tenant(map()) :: {:ok, Tenant.t()} | {:error, Ecto.Changeset.t()}
  def create_tenant(attrs) do
    attrs = Map.put_new(stringify(attrs), "tenant_secret", Crypto.generate_tenant_secret())

    %Tenant{}
    |> Tenant.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Persists workspace CRM settings.

  A blank token keeps the existing token for live providers, so admins can change
  the endpoint without retyping the secret. Switching to mock clears live CRM
  connection material for that workspace.
  """
  @spec update_crm_settings(Tenant.t(), map()) :: {:ok, Tenant.t()} | {:error, Ecto.Changeset.t()}
  def update_crm_settings(%Tenant{} = tenant, attrs) do
    attrs =
      attrs
      |> stringify()
      |> normalize_crm_setting_keys()
      |> preserve_existing_token_unless_mock()

    tenant
    |> Tenant.crm_settings_changeset(attrs)
    |> Repo.update()
  end

  @doc "Resolves a tenant to its cell + DSN. `nil` db_dsn means the default box."
  @spec resolve_route(Tenant.t() | Ecto.UUID.t()) :: {String.t(), String.t() | nil}
  def resolve_route(%Tenant{} = tenant), do: {tenant.cell_id, tenant.db_dsn}
  def resolve_route(id) when is_binary(id), do: resolve_route(get_tenant!(id))

  @doc "Runs `fun` inside this tenant's forced-RLS context (see `Nerve.Repo.with_tenant/2`)."
  @spec with_tenant(Tenant.t() | Ecto.UUID.t(), (-> result)) :: result when result: var
  def with_tenant(%Tenant{id: id}, fun), do: Repo.with_tenant(id, fun)
  def with_tenant(id, fun) when is_binary(id), do: Repo.with_tenant(id, fun)

  @doc "Derives a prospect's Plane B ref from this tenant's secret (keyed per tenant)."
  @spec prospect_ref(Tenant.t(), String.t()) :: String.t()
  def prospect_ref(%Tenant{tenant_secret: secret}, linkedin_url),
    do: Crypto.prospect_ref(secret, linkedin_url)

  @doc "This tenant's Plane B segment ref (global-key HMAC of the tenant id)."
  @spec tenant_ref(Tenant.t()) :: String.t()
  def tenant_ref(%Tenant{id: id}), do: Crypto.tenant_ref(id)

  defp stringify(map) do
    Map.new(map, fn {k, v} -> {to_string(k), v} end)
  end

  defp normalize_crm_setting_keys(attrs) do
    attrs
    |> rename_key("provider", "crm_provider")
    |> rename_key("api_base", "crm_api_base")
    |> rename_key("api_token", "crm_api_token")
  end

  defp rename_key(attrs, from, to) do
    case Map.fetch(attrs, from) do
      {:ok, value} -> attrs |> Map.delete(from) |> Map.put_new(to, value)
      :error -> attrs
    end
  end

  defp preserve_existing_token_unless_mock(%{"crm_provider" => "mock"} = attrs),
    do: Map.put(attrs, "crm_api_token", nil)

  defp preserve_existing_token_unless_mock(attrs) do
    token = attrs["crm_api_token"]

    if blank?(token) do
      attrs
      |> Map.delete("crm_api_token")
      |> Map.delete("api_token")
    else
      attrs
    end
  end

  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(nil), do: true
  defp blank?(_value), do: false
end
