defmodule Nerve.LinkedIn.SessionClient do
  @moduledoc "Read-only browser session validation for a LinkedIn account."

  def validate(account, assignment) do
    case Jason.decode(account.session_state) do
      {:ok, storage_state} -> validate_session(account, assignment, storage_state)
      _ -> {:error, :invalid_session_state}
    end
  end

  defp validate_session(account, assignment, storage_state) do
    body = %{
      linkedin_account_id: account.id,
      storage_state: storage_state,
      proxy_url: account.proxy_url,
      expected_profile_url: account.profile_url,
      expected_proxy_fingerprint: assignment.verified_fingerprint,
      expected_egress_ip: assignment.verified_egress_ip,
      locale: account.locale,
      timezone_id: account.timezone
    }

    request = Req.new(base_url: pool_url(), receive_timeout: 90_000) |> Req.merge(req_options())

    case Req.post(request, url: "/session/validate", json: body) do
      {:ok, %Req.Response{status: 200, body: %{"ok" => true} = result}} ->
        {:ok, result}

      {:ok,
       %Req.Response{
         status: 200,
         body: %{"ok" => false, "error" => reason, "session_health" => health}
       }} ->
        {:error, {:session_validation_failed, reason, health}}

      {:ok, %Req.Response{status: status}} ->
        {:error, {:browser_http, status}}

      {:error, reason} ->
        {:error, {:browser_transport, reason}}
    end
  end

  defp pool_url, do: Application.fetch_env!(:nerve, :seams)[:browser_pool_url]
  defp req_options, do: Application.get_env(:nerve, __MODULE__, [])[:req_options] || []
end
