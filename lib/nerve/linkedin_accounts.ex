defmodule Nerve.LinkedInAccounts do
  @moduledoc """
  LinkedIn account safety boundary.

  A tenant can have multiple LinkedIn identities, but each identity owns its own
  session file, proxy assignment, quota counters, health state, pause, and warm-up.
  """
  use Boundary, deps: [Nerve, Nerve.Repo, Nerve.Tenancy], exports: [Account]

  import Ecto.Query
  alias Nerve.{Repo, Tenancy}
  alias Nerve.LinkedInAccounts.Account
  alias Nerve.Tenancy.Tenant

  @spec create_account(Tenant.t(), map()) :: {:ok, Account.t()} | {:error, Ecto.Changeset.t()}
  def create_account(%Tenant{} = tenant, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      %Account{}
      |> Account.changeset(
        attrs
        |> stringify()
        |> Map.put("tenant_id", tenant.id)
        |> Map.put_new("session_key", "li-#{Ecto.UUID.generate()}")
        |> Map.put_new("timezone", tenant.timezone)
        |> Map.put_new("warmup_started_on", tenant.warmup_started_on)
      )
      |> Repo.insert()
    end)
  end

  @spec update_account(Tenant.t(), Account.t(), map()) ::
          {:ok, Account.t()} | {:error, Ecto.Changeset.t()}
  def update_account(%Tenant{} = tenant, %Account{} = account, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      account
      |> Account.changeset(
        attrs
        |> stringify()
        |> Map.put("tenant_id", tenant.id)
      )
      |> Repo.update()
    end)
  end

  @spec get!(Tenant.t(), Ecto.UUID.t()) :: Account.t()
  def get!(%Tenant{} = tenant, id) when is_binary(id) do
    Tenancy.with_tenant(tenant, fn -> Repo.get!(Account, id) end)
  end

  @spec default(Tenant.t()) :: {:ok, Account.t()} | {:error, term()}
  def default(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      case Repo.one(from a in Account, where: a.is_default == true, limit: 1) do
        %Account{} = account -> {:ok, account}
        nil -> create_default_inside_tenant(tenant)
      end
    end)
  end

  @spec default!(Tenant.t()) :: Account.t()
  def default!(%Tenant{} = tenant) do
    case default(tenant) do
      {:ok, account} -> account
      {:error, reason} -> raise "could not create default LinkedIn account: #{inspect(reason)}"
    end
  end

  @spec list(Tenant.t()) :: [Account.t()]
  def list(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(from a in Account, order_by: [desc: a.is_default, asc: a.label])
    end)
  end

  @spec pause(Tenant.t(), Account.t(), term(), String.t()) ::
          {:ok, Account.t()} | {:error, Ecto.Changeset.t()}
  def pause(%Tenant{} = tenant, %Account{} = account, reason, health_status \\ "unknown") do
    Tenancy.with_tenant(tenant, fn ->
      account
      |> Account.pause_changeset(reason, health_status)
      |> Repo.update()
    end)
  end

  @spec reactivate(Tenant.t(), Account.t()) :: {:ok, Account.t()} | {:error, Ecto.Changeset.t()}
  def reactivate(%Tenant{} = tenant, %Account{} = account) do
    Tenancy.with_tenant(tenant, fn ->
      account
      |> Account.reactivate_changeset()
      |> Repo.update()
    end)
  end

  @spec require_reauth(Tenant.t(), Account.t(), String.t()) ::
          {:ok, Account.t()} | {:error, Ecto.Changeset.t()}
  def require_reauth(%Tenant{} = tenant, %Account{} = account, health_status \\ "expired") do
    Tenancy.with_tenant(tenant, fn ->
      account
      |> Account.reauth_required_changeset(health_status)
      |> Repo.update()
    end)
  end

  defp create_default_inside_tenant(%Tenant{} = tenant) do
    %Account{}
    |> Account.changeset(%{
      tenant_id: tenant.id,
      label: "Default LinkedIn account",
      session_key: "default-#{tenant.id}",
      status: "active",
      health_status: "unknown",
      timezone: tenant.timezone,
      warmup_started_on: tenant.warmup_started_on,
      is_default: true
    })
    |> Repo.insert()
  end

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
