defmodule Nerve.BrowserOps.ProxyControl do
  @moduledoc """
  The self-hosted proxy control plane (.docs/06): per-LinkedIn-account IP
  assignment + metering. Each LinkedIn account egresses from its own dedicated
  residential endpoint. There is no gateway fallback for browser actions; if an
  account has no active proxy, the caller must pause it fail-closed.
  """
  alias Nerve.{LinkedInAccounts, Repo, Tenancy}
  alias Nerve.BrowserOps.Assignment
  alias Nerve.LinkedInAccounts.Account
  alias Nerve.Tenancy.Tenant

  @doc "The pinned proxy endpoint for the tenant's default LinkedIn account."
  @spec endpoint_for(Tenant.t()) ::
          {:ok, String.t()} | {:error, :proxy_not_configured | :proxy_not_active}
  def endpoint_for(%Tenant{} = tenant) do
    with {:ok, account} <- LinkedInAccounts.default(tenant) do
      endpoint_for(tenant, account)
    end
  end

  @doc "The pinned proxy endpoint for a LinkedIn account. Browser dispatch fails closed without one."
  @spec endpoint_for(Tenant.t(), Account.t()) ::
          {:ok, String.t()} | {:error, :proxy_not_configured | :proxy_not_active}
  def endpoint_for(%Tenant{} = tenant, %Account{} = account) do
    Tenancy.with_tenant(tenant, fn ->
      case Repo.get(Assignment, account.id) do
        %Assignment{proxy_url: url, status: "active"} when is_binary(url) -> {:ok, url}
        %Assignment{} -> {:error, :proxy_not_active}
        nil -> {:error, :proxy_not_configured}
      end
    end)
  end

  @doc "Returns the stored proxy assignment for a LinkedIn account."
  @spec assignment_for(Tenant.t(), Account.t()) :: Assignment.t() | nil
  def assignment_for(%Tenant{} = tenant, %Account{} = account) do
    Tenancy.with_tenant(tenant, fn -> Repo.get(Assignment, account.id) end)
  end

  @doc "Reactively assigns the tenant's default LinkedIn account its dedicated proxy endpoint."
  @spec provision(Tenant.t(), String.t(), String.t() | nil) ::
          {:ok, Assignment.t()} | {:error, Ecto.Changeset.t()}
  def provision(%Tenant{} = tenant, proxy_url, provider_ref \\ nil) do
    with {:ok, account} <- LinkedInAccounts.default(tenant) do
      provision(tenant, account, proxy_url, provider_ref)
    end
  end

  @doc "Reactively assigns a LinkedIn account its dedicated proxy endpoint."
  @spec provision(Tenant.t(), Account.t(), String.t(), String.t() | nil) ::
          {:ok, Assignment.t()} | {:error, Ecto.Changeset.t()}
  def provision(%Tenant{} = tenant, %Account{} = account, proxy_url, provider_ref) do
    Tenancy.with_tenant(tenant, fn ->
      %Assignment{}
      |> Assignment.changeset(%{
        linkedin_account_id: account.id,
        tenant_id: tenant.id,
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

  @doc "Usage metering for the tenant's default LinkedIn account."
  @spec meter(Tenant.t()) :: :ok
  def meter(%Tenant{} = tenant) do
    with {:ok, account} <- LinkedInAccounts.default(tenant) do
      meter(tenant, account)
    end
  end

  @doc "Per-LinkedIn-account usage metering for cost attribution (.docs/06)."
  @spec meter(Tenant.t(), Account.t()) :: :ok
  def meter(%Tenant{} = tenant, %Account{} = account) do
    Tenancy.with_tenant(tenant, fn ->
      case Repo.get(Assignment, account.id) do
        nil ->
          :ok

        %Assignment{} = assignment ->
          assignment
          |> Assignment.changeset(%{
            request_count: assignment.request_count + 1,
            last_used_at: DateTime.utc_now()
          })
          |> Repo.update()
      end
    end)

    :ok
  end
end
