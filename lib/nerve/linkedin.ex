defmodule Nerve.LinkedIn do
  @moduledoc "Tenant-scoped LinkedIn accounts and account-level safety state."
  use Boundary, deps: [Nerve, Nerve.Repo, Nerve.Tenancy], exports: [LinkedInAccount]

  import Ecto.Query
  alias Nerve.LinkedIn.{LinkedInAccount, SessionClient}
  alias Nerve.{Repo, Tenancy}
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

  def require_reauth(
        %Tenant{} = tenant,
        %LinkedInAccount{} = account,
        reason \\ "reauth_required"
      ) do
    update_account(tenant, account, %{
      status: "paused",
      health_status: "unhealthy",
      pause_reason: reason,
      paused_at: DateTime.utc_now(),
      last_health_checked_at: DateTime.utc_now()
    })
  end

  def validate_account(%Tenant{} = tenant, %LinkedInAccount{} = account) do
    case validate_connection_material(account) do
      :ok -> validate_browser_session(tenant, account)
      {:error, reason} -> fail_validation(tenant, account, reason)
    end
  end

  defp validate_browser_session(tenant, account) do
    case SessionClient.validate(account) do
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

  defp validate_connection_material(account) do
    cond do
      blank?(account.session_state) -> {:error, :session_state_missing}
      blank?(account.proxy_url) -> {:error, :proxy_missing}
      blank?(account.profile_url) -> {:error, :profile_url_missing}
      true -> :ok
    end
  end

  defp fail_validation(tenant, account, reason) do
    update_account(tenant, account, %{
      status: "paused",
      health_status: "unknown",
      pause_reason: Atom.to_string(reason),
      paused_at: DateTime.utc_now(),
      last_health_checked_at: DateTime.utc_now()
    })
  end

  defp health_from({:session_unhealthy, "challenged"}), do: "challenged"
  defp health_from({:session_unhealthy, "restricted"}), do: "restricted"
  defp health_from({:session_unhealthy, _}), do: "unhealthy"
  defp health_from(_), do: "unhealthy"

  defp blank?(value), do: value in [nil, ""]

  defp stringify(map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)
end
