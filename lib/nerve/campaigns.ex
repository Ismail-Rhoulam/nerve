defmodule Nerve.Campaigns do
  @moduledoc "Tenant-scoped campaign configuration and lifecycle."
  use Boundary, deps: [Nerve, Nerve.Repo, Nerve.Tenancy], exports: [Campaign]

  import Ecto.Query
  alias Nerve.{Repo, Tenancy}
  alias Nerve.Campaigns.Campaign
  alias Nerve.Tenancy.Tenant

  def create_campaign(%Tenant{} = tenant, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      # with_tenant runs inside a transaction; the tenant-scoped FK violation (binding another
      # tenant's account) must roll back to a savepoint so the caught {:error, changeset} survives.
      %Campaign{}
      |> Campaign.changeset(stringify(attrs) |> Map.put("tenant_id", tenant.id))
      |> Repo.insert(mode: :savepoint)
    end)
  end

  def update_campaign(%Tenant{} = tenant, %Campaign{} = campaign, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      campaign |> Campaign.changeset(stringify(attrs)) |> Repo.update()
    end)
  end

  def get_campaign!(%Tenant{} = tenant, id),
    do: Tenancy.with_tenant(tenant, fn -> Repo.get!(Campaign, id) end)

  def list_campaigns(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(from campaign in Campaign, order_by: campaign.name)
    end)
  end

  defp stringify(map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)
end
