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
      proxy_url: assignment.proxy_url,
      expected_profile_url: account.profile_url,
      expected_proxy_fingerprint: assignment.verified_fingerprint,
      expected_egress_ip: assignment.verified_egress_ip,
      locale: account.locale,
      timezone_id: account.timezone,
      connection_version: account.connection_version
    }

    request = Req.new(base_url: pool_url(), receive_timeout: 90_000) |> Req.merge(req_options())

    case Req.post(request, url: "/session/validate", json: body) do
      {:ok, %Req.Response{status: 200, body: %{"ok" => true} = result}} ->
        validate_success_response(account, result)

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

  defp validate_success_response(account, result) do
    expected_timezone = account.timezone
    expected_connection_version = account.connection_version

    with "ok" <- result["session_health"],
         ip when is_binary(ip) <- result["egress_ip"],
         true <- valid_ip?(ip),
         fingerprint when is_binary(fingerprint) <- result["proxy_fingerprint"],
         true <- Regex.match?(~r/^[0-9a-f]{64}$/, fingerprint),
         ^expected_connection_version <- result["connection_version"],
         ^expected_timezone <- result["egress_timezone"],
         true <- valid_country?(result["egress_country"]),
         authenticated when is_binary(authenticated) <- result["authenticated_profile_url"],
         {:ok, canonical, identifier} <- canonical_profile(authenticated),
         ^canonical <- authenticated,
         ^identifier <- result["profile_identifier"],
         storage_state when is_map(storage_state) <- result["storage_state"],
         true <- valid_storage_state?(storage_state) do
      {:ok, result}
    else
      _ -> {:error, :invalid_validation_response}
    end
  end

  defp valid_ip?(ip) do
    case :inet.parse_address(String.to_charlist(ip)) do
      {:ok, _address} -> true
      {:error, _reason} -> false
    end
  end

  defp valid_country?(nil), do: true

  defp valid_country?(country) when is_binary(country),
    do: Regex.match?(~r/^[A-Z]{2}$/, country)

  defp valid_country?(_country), do: false

  defp canonical_profile(value) do
    case URI.parse(value) do
      %URI{
        scheme: "https",
        host: host,
        path: path,
        query: nil,
        fragment: nil,
        userinfo: nil
      }
      when host in ["linkedin.com", "www.linkedin.com"] ->
        case Regex.run(~r{^/in/([^/?#]+)/$}, path || "") do
          [_, encoded] ->
            identifier = encoded |> URI.decode() |> String.downcase()
            {:ok, "https://www.linkedin.com/in/#{URI.encode(identifier)}/", identifier}

          _ ->
            :error
        end

      _ ->
        :error
    end
  end

  defp valid_storage_state?(%{"cookies" => cookies, "origins" => origins} = state) do
    Map.keys(state) |> Enum.sort() == ["cookies", "origins"] and
      is_list(cookies) and is_list(origins) and
      length(cookies) <= 5_000 and length(origins) <= 1_000 and
      Enum.all?(cookies, &is_map/1) and Enum.all?(origins, &is_map/1)
  end

  defp valid_storage_state?(_state), do: false
end
