defmodule Nerve.LinkedIn do
  @moduledoc "Tenant-scoped LinkedIn accounts and account-level safety state."
  use Boundary, deps: [Nerve, Nerve.Repo, Nerve.Tenancy], exports: [LinkedInAccount]

  import Ecto.Query
  alias Nerve.{Repo, Tenancy}
  alias Nerve.LinkedIn.LinkedInAccount
  alias Nerve.Tenancy.Tenant

  def create_account(%Tenant{} = tenant, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      %LinkedInAccount{}
      |> LinkedInAccount.changeset(stringify(attrs) |> Map.put("tenant_id", tenant.id))
      |> Repo.insert()
    end)
  end

  def update_account(%Tenant{} = tenant, %LinkedInAccount{} = account, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      account |> LinkedInAccount.changeset(stringify(attrs)) |> Repo.update()
    end)
  end

  def get_account!(%Tenant{} = tenant, id),
    do: Tenancy.with_tenant(tenant, fn -> Repo.get!(LinkedInAccount, id) end)

  def list_accounts(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(from account in LinkedInAccount, order_by: account.name)
    end)
  end

  def pause_account(%Tenant{} = tenant, %LinkedInAccount{} = account, reason) do
    update_account(tenant, account, %{
      status: "paused",
      pause_reason: reason,
      paused_at: DateTime.utc_now()
    })
  end

  def validate_account(%Tenant{} = tenant, %LinkedInAccount{} = account) do
    case Nerve.LinkedIn.SessionClient.validate(account) do
      :ok ->
        update_account(tenant, account, %{
          status: "active",
          health_status: "healthy",
          pause_reason: nil,
          paused_at: nil,
          last_health_checked_at: DateTime.utc_now(),
          warmup_started_on: account.warmup_started_on || Date.utc_today()
        })

      {:error, reason} ->
        update_account(tenant, account, %{
          status: "paused",
          health_status: health_from(reason),
          pause_reason: inspect(reason),
          paused_at: DateTime.utc_now(),
          last_health_checked_at: DateTime.utc_now()
        })
    end
  end

  defp health_from({:session_unhealthy, "challenged"}), do: "challenged"
  defp health_from({:session_unhealthy, "restricted"}), do: "restricted"
  defp health_from({:session_unhealthy, _}), do: "unhealthy"
  defp health_from(_), do: "unhealthy"

  defp stringify(map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)
end
