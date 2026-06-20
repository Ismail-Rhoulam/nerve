defmodule NerveWeb.UserSessionController do
  use NerveWeb, :controller

  alias Nerve.Accounts
  alias NerveWeb.UserAuth

  def create(conn, %{"user" => user_params}) do
    %{"email" => email, "password" => password} = user_params
    workspace = Map.get(user_params, "workspace", "")

    case Accounts.get_user_by_workspace_email_and_password(workspace, email, password) do
      {:ok, tenant, user} ->
        conn
        |> put_flash(:info, "Welcome back.")
        |> UserAuth.log_in_user(tenant, user, user_params)

      :error ->
        conn
        |> put_flash(:error, "Invalid workspace, email, or password.")
        |> put_flash(:email, String.slice(email, 0, 160))
        |> redirect(to: ~p"/login")
    end
  end

  def delete(conn, _params) do
    conn
    |> put_flash(:info, "Logged out successfully.")
    |> UserAuth.log_out_user()
  end
end
