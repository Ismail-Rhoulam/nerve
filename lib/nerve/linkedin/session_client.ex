defmodule Nerve.LinkedIn.SessionClient do
  @moduledoc "Read-only browser session validation for a LinkedIn account."

  def validate(account) do
    id = Ecto.UUID.generate()

    body = %{
      action: "profile_view",
      user_id: account.id,
      linkedin_account_id: account.id,
      action_attempt_id: id,
      idempotency_key: "health-check-#{id}",
      params: %{profile_url: account.profile_url, timezone_id: account.timezone},
      proxy_url: account.proxy_url,
      dry_run: true
    }

    request = Req.new(base_url: pool_url(), receive_timeout: 90_000) |> Req.merge(req_options())

    case Req.post(request, url: "/execute", json: body) do
      {:ok, %Req.Response{status: 200, body: %{"outcome" => "succeeded"}}} ->
        :ok

      {:ok, %Req.Response{body: %{"session_health" => health}}} ->
        {:error, {:session_unhealthy, health}}

      {:ok, %Req.Response{status: status}} ->
        {:error, {:browser_http, status}}

      {:error, reason} ->
        {:error, {:browser_transport, reason}}
    end
  end

  defp pool_url, do: Application.fetch_env!(:nerve, :seams)[:browser_pool_url]
  defp req_options, do: Application.get_env(:nerve, __MODULE__, [])[:req_options] || []
end
