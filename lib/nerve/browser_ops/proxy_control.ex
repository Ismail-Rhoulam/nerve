defmodule Nerve.LinkedIn.ProxyControl do
  @moduledoc "Allowlisted proxy provisioning, version fencing, history, and metering."

  import Ecto.Query

  alias Nerve.LinkedIn.{LinkedInAccount, ProxyAssignment, ProxyAssignmentHistory}
  alias Nerve.{Repo, Tenancy}
  alias Nerve.Tenancy.Tenant

  @type provider :: %{
          endpoint_template: String.t(),
          credential_version: pos_integer(),
          allow_private: boolean()
        }

  def available_providers do
    providers()
    |> Map.keys()
    |> Enum.sort()
  end

  @spec endpoint_for(Tenant.t(), Ecto.UUID.t()) :: {:ok, String.t()} | {:error, atom()}
  def endpoint_for(%Tenant{} = tenant, linkedin_account_id) do
    Tenancy.with_tenant(tenant, fn ->
      with %ProxyAssignment{status: "active"} = assignment <-
             Repo.get(ProxyAssignment, linkedin_account_id),
           {:ok, provider} <- provider(assignment.provider_ref),
           {:ok, endpoint} <-
             render_endpoint(provider, assignment.route_key, linkedin_account_id),
           :ok <- current_assignment(assignment, provider, endpoint) do
        {:ok, endpoint}
      else
        nil -> {:error, :proxy_assignment_missing}
        %ProxyAssignment{} -> {:error, :proxy_assignment_inactive}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  @spec provision(Tenant.t(), Ecto.UUID.t(), String.t()) ::
          {:ok, ProxyAssignment.t()} | {:error, term()}
  def provision(%Tenant{} = tenant, linkedin_account_id, provider_ref) do
    with {:ok, provider} <- provider(provider_ref),
         route_key <- route_key(linkedin_account_id),
         {:ok, endpoint} <- render_endpoint(provider, route_key, linkedin_account_id),
         :ok <- validate_endpoint(endpoint, provider.allow_private) do
      Repo.transaction(fn ->
        Repo.set_tenant!(tenant.id)

        account =
          Repo.one!(
            from account in LinkedInAccount,
              where: account.id == ^linkedin_account_id,
              lock: "FOR UPDATE"
          )

        current =
          Repo.one(
            from assignment in ProxyAssignment,
              where: assignment.linkedin_account_id == ^linkedin_account_id,
              lock: "FOR UPDATE"
          )

        changed? = assignment_changed?(current, provider_ref, provider, route_key, endpoint)

        if changed? do
          account
          |> LinkedInAccount.changeset(%{
            proxy_url: nil,
            connection_version: account.connection_version + 1,
            status: "paused",
            health_status: "unknown",
            pause_reason: "proxy_assignment_changed",
            paused_at: DateTime.utc_now()
          })
          |> Repo.update!()
        end

        assignment = current || %ProxyAssignment{linkedin_account_id: linkedin_account_id}

        updated =
          assignment
          |> ProxyAssignment.changeset(%{
            tenant_id: tenant.id,
            linkedin_account_id: linkedin_account_id,
            proxy_url: endpoint,
            provider_ref: provider_ref,
            route_key: route_key,
            credential_version: provider.credential_version,
            status: "active",
            verified_egress_ip: if(changed?, do: nil, else: assignment.verified_egress_ip),
            verified_fingerprint: if(changed?, do: nil, else: assignment.verified_fingerprint),
            verified_timezone: if(changed?, do: nil, else: assignment.verified_timezone),
            verified_country: if(changed?, do: nil, else: assignment.verified_country),
            verified_at: if(changed?, do: nil, else: assignment.verified_at),
            verified_connection_version:
              if(changed?, do: nil, else: assignment.verified_connection_version)
          })
          |> Repo.insert_or_update!()

        if changed? do
          %ProxyAssignmentHistory{}
          |> ProxyAssignmentHistory.changeset(%{
            tenant_id: tenant.id,
            linkedin_account_id: linkedin_account_id,
            provider_ref: provider_ref,
            credential_version: provider.credential_version,
            status: if(current, do: "replaced", else: "assigned")
          })
          |> Repo.insert!()
        end

        updated
      end)
      |> case do
        {:ok, assignment} -> {:ok, assignment}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  def meter(%Tenant{} = tenant, linkedin_account_id) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.update_all(
        from(assignment in ProxyAssignment,
          where: assignment.linkedin_account_id == ^linkedin_account_id
        ),
        inc: [request_count: 1],
        set: [last_used_at: DateTime.utc_now()]
      )
    end)

    :ok
  end

  defp current_assignment(assignment, provider, endpoint) do
    if assignment.credential_version == provider.credential_version and
         assignment.proxy_url == endpoint,
       do: :ok,
       else: {:error, :proxy_credentials_rotated}
  end

  defp assignment_changed?(nil, _provider_ref, _provider, _route_key, _endpoint), do: true

  defp assignment_changed?(assignment, provider_ref, provider, route_key, endpoint) do
    assignment.provider_ref != provider_ref or
      assignment.credential_version != provider.credential_version or
      assignment.route_key != route_key or
      assignment.proxy_url != endpoint
  end

  defp provider(provider_ref) when is_binary(provider_ref) do
    case Map.fetch(providers(), provider_ref) do
      {:ok, provider} -> {:ok, normalize_provider(provider)}
      :error -> {:error, :unsupported_proxy_provider}
    end
  end

  defp provider(_provider_ref), do: {:error, :unsupported_proxy_provider}

  defp providers do
    configured =
      Application.get_env(:nerve, __MODULE__, [])
      |> Keyword.get(:providers, %{})

    if map_size(configured) > 0,
      do: configured,
      else: raise("proxy provider configuration is required")
  end

  defp normalize_provider(provider) when is_list(provider), do: Map.new(provider)
  defp normalize_provider(provider) when is_map(provider), do: provider

  defp validate_endpoint(endpoint, allow_private) do
    case URI.parse(endpoint) do
      %URI{scheme: scheme, host: host, port: port}
      when scheme in ["http", "https", "socks5"] and is_binary(host) and
             is_integer(port) and port > 0 and port < 65_536 ->
        if private_destination?(host) and not allow_private,
          do: {:error, :unsafe_proxy_destination},
          else: :ok

      _ ->
        {:error, :invalid_proxy_provider_endpoint}
    end
  end

  defp render_endpoint(provider, route_key, account_id) do
    template = provider.endpoint_template

    if is_binary(template) and String.contains?(template, "{account_id}") and
         String.contains?(template, "{route_key}") do
      endpoint =
        template
        |> String.replace("{account_id}", account_id)
        |> String.replace("{route_key}", route_key)

      {:ok, endpoint}
    else
      {:error, :invalid_proxy_provider_template}
    end
  end

  defp route_key(account_id) do
    :crypto.mac(:hmac, :sha256, proxy_route_secret(), account_id)
    |> Base.url_encode64(padding: false)
    |> binary_part(0, 24)
  end

  defp proxy_route_secret do
    Application.fetch_env!(:nerve, __MODULE__)
    |> Keyword.fetch!(:route_secret)
  end

  defp private_destination?(host) do
    normalized = String.downcase(host)

    normalized in ["localhost", "metadata.google.internal"] or
      String.ends_with?(normalized, ".localhost") or
      private_ip?(normalized)
  end

  defp private_ip?(host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, {10, _, _, _}} -> true
      {:ok, {127, _, _, _}} -> true
      {:ok, {169, 254, _, _}} -> true
      {:ok, {172, second, _, _}} when second in 16..31 -> true
      {:ok, {192, 168, _, _}} -> true
      {:ok, {0, _, _, _}} -> true
      {:ok, {100, second, _, _}} when second in 64..127 -> true
      {:ok, {a, _, _, _, _, _, _, _}} when a in 0xFC00..0xFDFF -> true
      {:ok, {0xFE80, _, _, _, _, _, _, _}} -> true
      {:ok, {0, 0, 0, 0, 0, 0, 0, 1}} -> true
      _ -> false
    end
  end
end
