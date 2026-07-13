defmodule Nerve.BrowserOps.ProxyControl do
  @moduledoc """
  The self-hosted proxy control plane (.docs/06): per-tenant IP assignment +
  metering. Each tenant egresses from its OWN dedicated residential endpoint (never
  shared — invariant #5). Workers connect to our gateway, which holds provider
  credentials, so providers can be swapped without touching worker code. IPs are
  provisioned reactively (one per active user), not batch-bought ahead of demand.
  """
  alias Nerve.LinkedIn.ProxyAssignment
  alias Nerve.Repo
  alias Nerve.Tenancy
  alias Nerve.Tenancy.Tenant

  @doc "The pinned proxy endpoint for a tenant; falls back to the gateway default until provisioned."
  @spec endpoint_for(Tenant.t(), Ecto.UUID.t()) :: String.t()
  def endpoint_for(%Tenant{} = tenant, linkedin_account_id) do
    Tenancy.with_tenant(tenant, fn ->
      case Repo.get(ProxyAssignment, linkedin_account_id) do
        %ProxyAssignment{proxy_url: url, status: "active"} when is_binary(url) -> url
        _ -> default_gateway()
      end
    end)
  end

  @doc "Reactively assigns a tenant its dedicated proxy endpoint (called at onboarding)."
  @spec provision(Tenant.t(), Ecto.UUID.t(), String.t(), String.t() | nil) ::
          {:ok, ProxyAssignment.t()} | {:error, Ecto.Changeset.t()}
  def provision(%Tenant{} = tenant, linkedin_account_id, proxy_url, provider_ref \\ nil) do
    Tenancy.with_tenant(tenant, fn ->
      %ProxyAssignment{}
      |> ProxyAssignment.changeset(%{
        tenant_id: tenant.id,
        linkedin_account_id: linkedin_account_id,
        proxy_url: proxy_url,
        provider_ref: provider_ref,
        status: "active"
      })
      |> Repo.insert(
        on_conflict: {:replace, [:proxy_url, :provider_ref, :status, :updated_at]},
        conflict_target: :linkedin_account_id
      )
    end)
  end

  @doc "Per-tenant usage metering for cost attribution (.docs/06)."
  @spec meter(Tenant.t(), Ecto.UUID.t()) :: :ok
  def meter(%Tenant{} = tenant, linkedin_account_id) do
    Tenancy.with_tenant(tenant, fn ->
      case Repo.get(ProxyAssignment, linkedin_account_id) do
        nil ->
          :ok

        %ProxyAssignment{} = a ->
          a
          |> ProxyAssignment.changeset(%{
            request_count: a.request_count + 1,
            last_used_at: DateTime.utc_now()
          })
          |> Repo.update()
      end
    end)

    :ok
  end

  defp default_gateway, do: Application.fetch_env!(:nerve, :seams)[:proxy_gateway_url]
end
