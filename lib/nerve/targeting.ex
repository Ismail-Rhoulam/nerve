defmodule Nerve.Targeting do
  @moduledoc """
  ICP definitions (the onboarding output that drives discovery). RLS-scoped to the
  tenant. The Fit-filter half is the same vocabulary the scorer consumes; the
  signal half tells `Nerve.Discovery` where on LinkedIn to look.
  """
  use Boundary, deps: [Nerve, Nerve.Repo, Nerve.Tenancy], exports: [ICP]

  import Ecto.Query
  alias Nerve.{Repo, Tenancy}
  alias Nerve.Tenancy.Tenant
  alias Nerve.Targeting.ICP

  @spec create_icp(Tenant.t(), map()) :: {:ok, ICP.t()} | {:error, Ecto.Changeset.t()}
  def create_icp(%Tenant{} = tenant, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      profile_id = Ecto.UUID.generate()

      %ICP{}
      |> ICP.changeset(
        stringify(attrs)
        |> Map.merge(%{
          "tenant_id" => tenant.id,
          "profile_id" => profile_id,
          "version" => 1,
          "active" => true
        })
      )
      |> Repo.insert()
    end)
  end

  @doc "Creates and activates an immutable successor version of an ICP."
  @spec update_icp(Tenant.t(), ICP.t(), map()) :: {:ok, ICP.t()} | {:error, term()}
  def update_icp(%Tenant{} = tenant, %ICP{} = icp, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.transaction(fn ->
        current = Repo.one!(from i in ICP, where: i.id == ^icp.id, lock: "FOR UPDATE")

        {:ok, _} =
          current |> Ecto.Changeset.change(active: false, status: "paused") |> Repo.update()

        base =
          current
          |> Map.from_struct()
          |> Map.take([
            :name,
            :targeting,
            :signals,
            :fit_weights,
            :fit_threshold,
            :exclusions,
            :daily_source_cap,
            :sourcing_session_id
          ])
          |> stringify()

        changes =
          base
          |> Map.merge(stringify(attrs))
          |> Map.merge(%{
            "tenant_id" => tenant.id,
            "profile_id" => current.profile_id,
            "version" => current.version + 1,
            "active" => true,
            "status" => "active"
          })

        case %ICP{} |> ICP.changeset(changes) |> Repo.insert() do
          {:ok, version} -> version
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)
      |> case do
        {:ok, version} -> {:ok, version}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  @spec get_icp!(Tenant.t(), Ecto.UUID.t()) :: ICP.t()
  def get_icp!(%Tenant{} = tenant, id),
    do: Tenancy.with_tenant(tenant, fn -> Repo.get!(ICP, id) end)

  @spec list_active(Tenant.t()) :: [ICP.t()]
  def list_active(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(from i in ICP, where: i.active == true, order_by: i.name)
    end)
  end

  @doc "Stamps when discovery last ran for an ICP."
  def mark_sourced(%Tenant{} = tenant, %ICP{} = icp) do
    Tenancy.with_tenant(tenant, fn ->
      icp |> Ecto.Changeset.change(last_sourced_at: DateTime.utc_now()) |> Repo.update()
    end)
  end

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
