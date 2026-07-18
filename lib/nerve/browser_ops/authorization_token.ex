defmodule Nerve.BrowserOps.AuthorizationToken do
  @moduledoc "Short-lived signed capability for one final LinkedIn mutation authorization."

  @max_age_seconds 15 * 60

  def sign(tenant_id, attempt_id) do
    payload =
      Jason.encode!(%{
        "tenant_id" => tenant_id,
        "attempt_id" => attempt_id,
        "issued_at" => System.system_time(:second)
      })

    encoded = Base.url_encode64(payload, padding: false)
    encoded <> "." <> signature(encoded)
  end

  def verify(token) when is_binary(token) do
    with [encoded, supplied_signature] <- String.split(token, ".", parts: 2),
         true <- Plug.Crypto.secure_compare(signature(encoded), supplied_signature),
         {:ok, payload} <- Base.url_decode64(encoded, padding: false),
         {:ok, claims} <- Jason.decode(payload),
         :ok <- fresh(claims["issued_at"]),
         tenant_id when is_binary(tenant_id) <- claims["tenant_id"],
         attempt_id when is_binary(attempt_id) <- claims["attempt_id"] do
      {:ok, %{tenant_id: tenant_id, attempt_id: attempt_id}}
    else
      _ -> {:error, :invalid_authorization_token}
    end
  end

  def verify(_token), do: {:error, :invalid_authorization_token}

  defp fresh(issued_at) when is_integer(issued_at) do
    age = System.system_time(:second) - issued_at
    if age in 0..@max_age_seconds, do: :ok, else: {:error, :expired_authorization_token}
  end

  defp fresh(_issued_at), do: {:error, :invalid_authorization_token}

  defp signature(encoded) do
    :crypto.mac(:hmac, :sha256, secret(), encoded)
    |> Base.url_encode64(padding: false)
  end

  defp secret, do: Application.fetch_env!(:nerve, :browser_authorization_secret)
end
