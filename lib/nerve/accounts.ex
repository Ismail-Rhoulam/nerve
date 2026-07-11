defmodule Nerve.Accounts do
  @moduledoc """
  Operator accounts + session tokens. Auth is **workspace-scoped**: the caller
  resolves the tenant first (by slug), and every user/token query then runs inside
  that tenant's forced-RLS context — so a forced-RLS users table is correct and
  there is never a pre-context cross-tenant read (.docs/03).
  """
  use Boundary, deps: [Nerve, Nerve.Repo, Nerve.Tenancy], exports: [User]

  alias Nerve.Repo
  alias Nerve.Tenancy
  alias Nerve.Tenancy.Tenant
  alias Nerve.Accounts.{User, UserToken}

  @role_order %{"admin" => 0, "operator" => 1, "reviewer" => 2, "viewer" => 3}

  @permissions %{
    "admin" => [
      :manage_team,
      :manage_integrations,
      :manage_workflows,
      :manage_prospects,
      :review_drafts
    ],
    "operator" => [:manage_workflows, :manage_prospects],
    "reviewer" => [:review_drafts],
    "viewer" => []
  }

  @doc "Registers an operator inside a tenant's context."
  @spec register_user(Tenant.t(), map()) :: {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def register_user(%Tenant{} = tenant, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      %User{}
      |> User.registration_changeset(stringify(attrs) |> Map.put("tenant_id", tenant.id))
      |> Repo.insert()
    end)
  end

  @doc "Lists operators in a tenant workspace, grouped by role then email."
  @spec list_users(Tenant.t()) :: [User.t()]
  def list_users(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      import Ecto.Query

      Repo.all(from u in User, order_by: [asc: u.role, asc: u.email])
    end)
    |> Enum.sort_by(fn user -> {role_rank(user.role), user.email} end)
  end

  @doc "All supported workspace roles in display order."
  @spec roles() :: [String.t()]
  def roles, do: User.roles()

  @doc "Updates a member role. Admins are expected to guard this at the caller boundary."
  @spec update_user_role(Tenant.t(), User.t(), String.t()) ::
          {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def update_user_role(%Tenant{} = tenant, %User{} = user, role) when is_binary(role) do
    Tenancy.with_tenant(tenant, fn ->
      user
      |> Ecto.Changeset.cast(%{"role" => role}, [:role])
      |> Ecto.Changeset.validate_inclusion(:role, User.roles())
      |> Repo.update()
    end)
  end

  @doc "Returns true when a user has a named workspace permission."
  @spec can?(User.t() | nil, atom()) :: boolean()
  def can?(%User{role: "admin"}, _permission), do: true

  def can?(%User{role: role}, permission) when is_atom(permission) do
    @permissions
    |> Map.get(role, [])
    |> Enum.member?(permission)
  end

  def can?(_user, _permission), do: false

  @doc """
  Authenticates by workspace + email + password. Resolves the tenant by slug, then
  looks the user up inside that tenant's RLS context and verifies the password
  (constant-time, even when the user is missing).
  """
  @spec get_user_by_workspace_email_and_password(String.t(), String.t(), String.t()) ::
          {:ok, Tenant.t(), User.t()} | :error
  def get_user_by_workspace_email_and_password(workspace, email, password)
      when is_binary(email) and is_binary(password) do
    with %Tenant{} = tenant <- resolve_workspace(workspace) do
      user =
        Tenancy.with_tenant(tenant, fn ->
          Repo.get_by(User, email: String.downcase(email))
        end)

      if User.valid_password?(user, password) do
        {:ok, tenant, user}
      else
        :error
      end
    else
      _ -> :error
    end
  end

  @doc "Resolves the login workspace. Blank slug defaults to the sole tenant if exactly one exists."
  @spec resolve_workspace(String.t() | nil) :: Tenant.t() | nil
  def resolve_workspace(slug) when is_binary(slug) and slug != "", do: Tenancy.get_by_slug(slug)

  def resolve_workspace(_) do
    case Tenancy.list_active() do
      [only] -> only
      _ -> nil
    end
  end

  @doc "Issues a session token for the user (within their tenant context)."
  @spec generate_user_session_token(Tenant.t(), User.t()) :: binary()
  def generate_user_session_token(%Tenant{} = tenant, %User{} = user) do
    {token, user_token} = UserToken.build_session_token(user)
    Tenancy.with_tenant(tenant, fn -> Repo.insert!(user_token) end)
    token
  end

  @doc "Loads the user for a session token within the given tenant context."
  @spec get_user_by_session_token(Ecto.UUID.t(), binary()) :: User.t() | nil
  def get_user_by_session_token(tenant_id, token) when is_binary(tenant_id) do
    Tenancy.with_tenant(tenant_id, fn ->
      Repo.one(UserToken.verify_session_token_query(token))
    end)
  end

  @doc "Deletes a session token (logout)."
  @spec delete_user_session_token(Ecto.UUID.t(), binary()) :: :ok
  def delete_user_session_token(tenant_id, token) when is_binary(tenant_id) do
    Tenancy.with_tenant(tenant_id, fn ->
      Repo.delete_all(UserToken.by_token_and_context_query(token, "session"))
    end)

    :ok
  end

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  defp role_rank(role), do: Map.get(@role_order, role, 99)
end
