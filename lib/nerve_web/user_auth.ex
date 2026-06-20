defmodule NerveWeb.UserAuth do
  @moduledoc """
  Session auth plug + LiveView `on_mount` hooks. The session carries both the
  session token and the `tenant_id`, so every lookup re-enters the user's forced-RLS
  tenant context. `current_tenant` is assigned alongside `current_user` for the UI.
  """
  use NerveWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias Nerve.Accounts
  alias Nerve.Tenancy

  def log_in_user(conn, tenant, user, params \\ %{}) do
    token = Accounts.generate_user_session_token(tenant, user)
    user_return_to = get_session(conn, :user_return_to)

    conn
    |> renew_session()
    |> put_token_in_session(token, tenant.id)
    |> maybe_write_remember_me_cookie(params)
    |> redirect(to: user_return_to || signed_in_path(conn))
  end

  def log_out_user(conn) do
    token = get_session(conn, :user_token)
    tenant_id = get_session(conn, :tenant_id)

    if token && tenant_id, do: Accounts.delete_user_session_token(tenant_id, token)

    if live_socket_id = get_session(conn, :live_socket_id) do
      NerveWeb.Endpoint.broadcast(live_socket_id, "disconnect", %{})
    end

    conn
    |> renew_session()
    |> redirect(to: ~p"/login")
  end

  def fetch_current_user(conn, _opts) do
    token = get_session(conn, :user_token)
    tenant_id = get_session(conn, :tenant_id)
    user = token && tenant_id && Accounts.get_user_by_session_token(tenant_id, token)

    conn
    |> assign(:current_user, user)
    |> assign(:current_tenant, user && Tenancy.get_tenant!(tenant_id))
  end

  def redirect_if_user_is_authenticated(conn, _opts) do
    if conn.assigns[:current_user] do
      conn |> redirect(to: signed_in_path(conn)) |> halt()
    else
      conn
    end
  end

  def require_authenticated_user(conn, _opts) do
    if conn.assigns[:current_user] do
      conn
    else
      conn
      |> put_flash(:error, "You must log in to access this page.")
      |> maybe_store_return_to()
      |> redirect(to: ~p"/login")
      |> halt()
    end
  end

  # --- LiveView mounts -------------------------------------------------------
  def on_mount(:mount_current_user, _params, session, socket) do
    {:cont, mount_current_user(socket, session)}
  end

  def on_mount(:ensure_authenticated, _params, session, socket) do
    socket = mount_current_user(socket, session)

    if socket.assigns.current_user do
      {:cont, socket}
    else
      socket =
        socket
        |> Phoenix.LiveView.put_flash(:error, "You must log in to access this page.")
        |> Phoenix.LiveView.redirect(to: ~p"/login")

      {:halt, socket}
    end
  end

  def on_mount(:redirect_if_user_is_authenticated, _params, session, socket) do
    socket = mount_current_user(socket, session)

    if socket.assigns.current_user do
      {:halt, Phoenix.LiveView.redirect(socket, to: signed_in_path(socket))}
    else
      {:cont, socket}
    end
  end

  defp mount_current_user(socket, session) do
    Phoenix.Component.assign_new(socket, :current_user, fn ->
      with token when is_binary(token) <- session["user_token"],
           tenant_id when is_binary(tenant_id) <- session["tenant_id"] do
        Accounts.get_user_by_session_token(tenant_id, token)
      else
        _ -> nil
      end
    end)
    |> Phoenix.Component.assign_new(:current_tenant, fn ->
      with tenant_id when is_binary(tenant_id) <- session["tenant_id"] do
        Tenancy.get_tenant!(tenant_id)
      else
        _ -> nil
      end
    end)
  end

  defp put_token_in_session(conn, token, tenant_id) do
    conn
    |> put_session(:user_token, token)
    |> put_session(:tenant_id, tenant_id)
    |> put_session(:live_socket_id, "users_sessions:#{Base.url_encode64(token)}")
  end

  defp maybe_write_remember_me_cookie(conn, _params), do: conn

  defp renew_session(conn) do
    conn
    |> configure_session(renew: true)
    |> clear_session()
  end

  defp maybe_store_return_to(%{method: "GET"} = conn) do
    put_session(conn, :user_return_to, current_path(conn))
  end

  defp maybe_store_return_to(conn), do: conn

  defp signed_in_path(_conn), do: ~p"/"
end
