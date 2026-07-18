defmodule NerveWeb.MutationAuthorizationController do
  use NerveWeb, :controller

  alias Nerve.BrowserOps

  def authorize(conn, %{"action_attempt_id" => attempt_id}) do
    with {:ok, token} <- bearer_token(conn),
         :ok <- BrowserOps.authorize_token(token, attempt_id) do
      send_resp(conn, :no_content, "")
    else
      {:error, :invalid_authorization_token} ->
        conn |> put_status(:unauthorized) |> json(%{error: "invalid_authorization_token"})

      {:error, reason} ->
        conn |> put_status(:conflict) |> json(%{error: normalize_reason(reason)})

      _ ->
        conn |> put_status(:unauthorized) |> json(%{error: "authorization_denied"})
    end
  end

  def authorize(conn, _params) do
    conn |> put_status(:unprocessable_entity) |> json(%{error: "action_attempt_id_required"})
  end

  defp bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] when byte_size(token) > 0 -> {:ok, token}
      _ -> {:error, :invalid_authorization_token}
    end
  end

  defp normalize_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp normalize_reason(reason), do: inspect(reason)
end
