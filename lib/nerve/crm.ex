defmodule Nerve.CRM do
  @moduledoc """
  CRM sync facade for SQL-ready prospects.

  The facade owns durable state and audit behavior; provider modules only perform
  the external upsert and return a CRM object id/action.
  """
  use Boundary,
    deps: [Nerve, Nerve.Prospects, Nerve.Tenancy],
    exports: [Adapter, MockAdapter, HubSpotAdapter, SyncWorker]

  alias Nerve.CRM.SyncWorker
  alias Nerve.Prospects
  alias Nerve.Prospects.Prospect
  alias Nerve.Tenancy
  alias Nerve.Tenancy.Tenant

  @default_system "hubspot"

  @type sync_error :: :not_sql | {:sync_failed, Prospect.t()} | term()

  @doc "Returns operator-safe CRM configuration metadata without exposing secrets."
  @spec configuration(Tenant.t() | nil) :: map()
  def configuration(tenant \\ nil) do
    effective = effective_config(tenant)
    provider = effective.provider
    provider_cfg = effective.provider_config
    credential_status = credential_status(provider, provider_cfg)

    %{
      provider: provider,
      source: effective.source,
      adapter: effective.adapter,
      adapter_name: adapter_name(effective.adapter),
      mode: connector_mode(effective.adapter),
      api_base: provider_cfg[:api_base],
      credential_status: credential_status,
      ready: credential_status != :missing
    }
  end

  @doc "Runs an explicit CRM connector health check for the active adapter."
  @spec test_connection(Tenant.t() | nil) :: {:ok, map()} | {:error, map()}
  def test_connection(tenant \\ nil) do
    effective = effective_config(tenant)
    config = configuration(tenant)

    if config.ready do
      case effective.adapter.test_connection(effective.provider_config) do
        {:ok, result} ->
          {:ok,
           Map.merge(config, %{
             status: :ok,
             message: result_message(result, "CRM connector is reachable.")
           })}

        {:error, reason} ->
          {:error,
           Map.merge(config, %{
             status: :error,
             message: crm_error(reason),
             failure_kind: failure_kind(reason)
           })}
      end
    else
      {:error,
       Map.merge(config, %{
         status: :error,
         message: missing_credentials_message(config.provider),
         failure_kind: "missing_credentials"
       })}
    end
  end

  @doc "Persists workspace CRM settings and returns the refreshed safe configuration."
  @spec update_configuration(Tenant.t(), map()) ::
          {:ok, Tenant.t(), map()} | {:error, Ecto.Changeset.t()}
  def update_configuration(%Tenant{} = tenant, attrs) do
    with {:ok, updated} <- Tenancy.update_crm_settings(tenant, attrs) do
      {:ok, updated, configuration(updated)}
    end
  end

  @doc "Enqueues a durable background CRM sync for a pending/failed SQL prospect."
  @spec enqueue_sync(Tenant.t(), Prospect.t(), keyword()) ::
          {:ok, Oban.Job.t() | :skipped} | {:error, term()}
  def enqueue_sync(%Tenant{} = tenant, %Prospect{} = prospect, opts \\ []) do
    prospect = Prospects.get!(tenant, prospect.id)

    if sync_enqueueable?(prospect) do
      args = %{tenant_id: tenant.id, prospect_id: prospect.id}

      args
      |> SyncWorker.new(schedule_in: Keyword.get(opts, :schedule_in, 0))
      |> Oban.insert()
    else
      {:ok, :skipped}
    end
  end

  @doc "Synchronizes one SQL-ready prospect to the configured CRM connector."
  @spec sync_prospect(Tenant.t(), Prospect.t(), map()) ::
          {:ok, Prospect.t()} | {:error, sync_error()}
  def sync_prospect(%Tenant{} = tenant, %Prospect{} = prospect, attrs \\ %{}) do
    attrs = stringify_keys(attrs)
    prospect = Prospects.get!(tenant, prospect.id)

    with :ok <- ensure_sql(prospect) do
      effective = effective_config(tenant)
      crm_system = crm_system(prospect, attrs, effective.provider)

      adapter_attrs =
        attrs
        |> Map.put("crm_system", crm_system)
        |> Map.put("crm_config", effective.provider_config)

      case effective.adapter.sync(prospect, adapter_attrs) do
        {:ok, result} ->
          Prospects.record_crm_sync_success(
            tenant,
            prospect,
            Map.merge(result, %{
              "source" => attrs["source"] || "operator",
              "crm_system" => crm_system
            })
          )

        {:error, reason} ->
          failure_attrs = %{
            "source" => attrs["source"] || "operator",
            "crm_system" => crm_system,
            "crm_action" => "upsert",
            "failure_kind" => failure_kind(reason),
            "crm_sync_error" => crm_error(reason)
          }

          case Prospects.record_crm_sync_failure(tenant, prospect, failure_attrs) do
            {:ok, failed} -> {:error, {:sync_failed, failed}}
            {:error, persist_reason} -> {:error, persist_reason}
          end
      end
    end
  end

  @doc "Synchronizes every pending/failed SQL prospect for a tenant."
  @spec sync_pending(Tenant.t()) :: %{ok: non_neg_integer(), failed: non_neg_integer()}
  def sync_pending(%Tenant{} = tenant) do
    tenant
    |> Prospects.crm_sync_queue()
    |> Enum.reduce(%{ok: 0, failed: 0}, fn prospect, acc ->
      case sync_prospect(tenant, prospect, %{"source" => "bulk_operator"}) do
        {:ok, _prospect} -> Map.update!(acc, :ok, &(&1 + 1))
        {:error, _reason} -> Map.update!(acc, :failed, &(&1 + 1))
      end
    end)
  end

  defp ensure_sql(%Prospect{status: "sql"}), do: :ok
  defp ensure_sql(_prospect), do: {:error, :not_sql}

  defp sync_enqueueable?(%Prospect{status: "sql", crm_sync_status: status})
       when status in ["pending", "failed"],
       do: true

  defp sync_enqueueable?(_prospect), do: false

  defp crm_system(%Prospect{} = prospect, attrs, default_provider) do
    attrs["crm_system"]
    |> blank_fallback(configured_crm_system(prospect.crm_system))
    |> blank_fallback(default_provider)
    |> blank_fallback(@default_system)
    |> normalize_label()
  end

  defp configured_crm_system("unspecified"), do: nil
  defp configured_crm_system(value), do: value

  defp crm_error(:crm_unavailable), do: "CRM connector unavailable"
  defp crm_error({:missing_credentials, provider}), do: "Missing #{provider} credentials"
  defp crm_error({:hubspot_http, status, _body}), do: "HubSpot API error #{status}"
  defp crm_error(:empty_contact_payload), do: "Prospect has no contact fields to sync"
  defp crm_error(reason), do: inspect(reason)

  defp failure_kind(:crm_unavailable), do: "connector_unavailable"
  defp failure_kind({:missing_credentials, _provider}), do: "missing_credentials"
  defp failure_kind({:hubspot_http, status, _body}) when status in [401, 403], do: "auth_failed"
  defp failure_kind({:hubspot_http, 429, _body}), do: "rate_limited"

  defp failure_kind({:hubspot_http, status, _body}) when status >= 500,
    do: "connector_unavailable"

  defp failure_kind(:empty_contact_payload), do: "invalid_payload"
  defp failure_kind(_reason), do: "api_error"

  defp effective_config(%Tenant{crm_provider: provider} = tenant) when not is_nil(provider) do
    provider = normalize_label(provider)
    cfg = crm_config()

    %{
      source: :workspace,
      provider: provider,
      adapter: adapter_for_provider(provider, cfg[:adapter]),
      provider_config: tenant_provider_config(provider, tenant, cfg)
    }
  end

  defp effective_config(%Tenant{}), do: effective_config(nil)

  defp effective_config(nil) do
    cfg = crm_config()
    fallback_adapter = cfg[:adapter] || Nerve.CRM.MockAdapter
    provider = normalize_label(cfg[:provider] || provider_from_adapter(fallback_adapter))

    %{
      source: :environment,
      provider: provider,
      adapter: adapter_for_provider(provider, fallback_adapter),
      provider_config: env_provider_config(provider, cfg)
    }
  end

  defp crm_config, do: Application.get_env(:nerve, __MODULE__, [])

  defp tenant_provider_config("hubspot", %Tenant{} = tenant, cfg) do
    env_cfg = env_provider_config("hubspot", cfg)

    [
      api_base: tenant.crm_api_base || env_cfg[:api_base] || "https://api.hubapi.com",
      api_token: tenant.crm_api_token
    ]
  end

  defp tenant_provider_config(_provider, _tenant, _cfg), do: []

  defp env_provider_config("hubspot", cfg), do: cfg[:hubspot] || []
  defp env_provider_config(_provider, _cfg), do: []

  defp credential_status("hubspot", cfg) do
    if blank?(cfg[:api_token]), do: :missing, else: :configured
  end

  defp credential_status(_provider, _cfg), do: :not_required

  defp provider_from_adapter(Nerve.CRM.HubSpotAdapter), do: "hubspot"
  defp provider_from_adapter(Nerve.CRM.MockAdapter), do: "mock"

  defp provider_from_adapter(adapter) when is_atom(adapter) do
    adapter
    |> Module.split()
    |> List.last()
    |> normalize_label()
  end

  defp adapter_name(adapter) when is_atom(adapter) do
    adapter
    |> Module.split()
    |> List.last()
  end

  defp adapter_for_provider("hubspot", _fallback), do: Nerve.CRM.HubSpotAdapter
  defp adapter_for_provider("mock", _fallback), do: Nerve.CRM.MockAdapter
  defp adapter_for_provider(_provider, fallback), do: fallback || Nerve.CRM.MockAdapter

  defp connector_mode(Nerve.CRM.MockAdapter), do: :mock
  defp connector_mode(_adapter), do: :live

  defp result_message(result, fallback) do
    Map.get(result, :message) || Map.get(result, "message") || fallback
  end

  defp missing_credentials_message("hubspot"), do: "Missing hubspot credentials"
  defp missing_credentials_message(provider), do: "Missing #{provider} credentials"

  defp blank_fallback(value, fallback) do
    if blank?(value), do: fallback, else: value
  end

  defp normalize_label(nil), do: "unknown"

  defp normalize_label(value) do
    value
    |> to_string()
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "_")
    |> String.trim("_")
    |> case do
      "" -> "unknown"
      label -> label
    end
  end

  defp stringify_keys(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(nil), do: true
  defp blank?(_value), do: false
end
