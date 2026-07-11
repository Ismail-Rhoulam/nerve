defmodule Nerve.CRM.HubSpotAdapter do
  @moduledoc """
  HubSpot CRM contact adapter.

  Uses private-app bearer auth and the CRM v3 contacts API:
  search by email, update by object id, or create when no match exists.
  """
  @behaviour Nerve.CRM.Adapter

  alias Nerve.Prospects.Prospect

  @impl true
  def sync(%Prospect{} = prospect, attrs) do
    with {:ok, req} <- req(attrs["crm_config"] || attrs[:crm_config]),
         {:ok, payload} <- contact_payload(prospect),
         {:ok, action, id} <- upsert_contact(req, prospect, payload) do
      {:ok,
       %{
         "crm_action" => action,
         "external_crm_ref" => id
       }}
    end
  end

  @impl true
  def test_connection(config) do
    with {:ok, req} <- req(config) do
      case Req.get(req, url: "/crm/v3/objects/contacts", params: [limit: 1, properties: "email"]) do
        {:ok, %Req.Response{status: 200}} ->
          {:ok, %{message: "HubSpot API reachable."}}

        other ->
          handle_error(other)
      end
    end
  end

  defp upsert_contact(req, %Prospect{external_crm_ref: id}, payload) when is_binary(id) do
    id = String.trim(id)

    if id == "" do
      find_or_create_contact(req, payload)
    else
      update_contact(req, id, payload)
    end
  end

  defp upsert_contact(req, %Prospect{}, payload), do: find_or_create_contact(req, payload)

  defp find_or_create_contact(req, payload) do
    case payload["email"] do
      nil ->
        create_contact(req, payload)

      email ->
        case search_contact(req, email) do
          {:ok, nil} -> create_contact(req, payload)
          {:ok, id} -> update_contact(req, id, payload)
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp search_contact(req, email) do
    body = %{
      filterGroups: [
        %{
          filters: [
            %{propertyName: "email", operator: "EQ", value: email}
          ]
        }
      ],
      properties: ["email"],
      limit: 1
    }

    case Req.post(req, url: "/crm/v3/objects/contacts/search", json: body) do
      {:ok, %Req.Response{status: 200, body: %{"results" => [%{"id" => id} | _]}}} ->
        {:ok, id}

      {:ok, %Req.Response{status: 200, body: _body}} ->
        {:ok, nil}

      other ->
        handle_error(other)
    end
  end

  defp create_contact(req, payload) do
    case Req.post(req, url: "/crm/v3/objects/contacts", json: %{properties: payload}) do
      {:ok, %Req.Response{status: status, body: %{"id" => id}}} when status in 200..201 ->
        {:ok, "created", id}

      other ->
        handle_error(other)
    end
  end

  defp update_contact(req, id, payload) do
    case Req.patch(req, url: "/crm/v3/objects/contacts/#{id}", json: %{properties: payload}) do
      {:ok, %Req.Response{status: 200, body: %{"id" => id}}} ->
        {:ok, "updated", id}

      other ->
        handle_error(other)
    end
  end

  defp contact_payload(%Prospect{} = prospect) do
    {firstname, lastname} = split_name(prospect.full_name)

    %{
      "email" => blank_to_nil(prospect.email),
      "firstname" => firstname,
      "lastname" => lastname,
      "company" => blank_to_nil(prospect.company_name),
      "jobtitle" => blank_to_nil(prospect.title),
      "lifecyclestage" => "salesqualifiedlead"
    }
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
    |> case do
      payload when map_size(payload) > 0 -> {:ok, payload}
      _payload -> {:error, :empty_contact_payload}
    end
  end

  defp split_name(nil), do: {nil, nil}

  defp split_name(name) do
    case name |> to_string() |> String.trim() |> String.split(~r/\s+/, parts: 2) do
      [] -> {nil, nil}
      [""] -> {nil, nil}
      [first] -> {first, nil}
      [first, last] -> {first, last}
    end
  end

  defp req(config) do
    cfg = hubspot_config(config)
    token = cfg_get(cfg, :api_token)

    if blank?(token) do
      {:error, {:missing_credentials, :hubspot}}
    else
      req =
        Req.new(
          base_url: cfg_get(cfg, :api_base) || "https://api.hubapi.com",
          headers: [{"authorization", "Bearer #{token}"}],
          receive_timeout: 15_000,
          retry: :transient,
          max_retries: 2
        )
        |> Req.merge(req_options())

      {:ok, req}
    end
  end

  defp handle_error({:ok, %Req.Response{status: status, body: body}}),
    do: {:error, {:hubspot_http, status, body}}

  defp handle_error({:error, reason}), do: {:error, reason}

  defp hubspot_config(config) when is_map(config) or is_list(config), do: config
  defp hubspot_config(_config), do: Application.get_env(:nerve, Nerve.CRM, [])[:hubspot] || []
  defp req_options, do: Application.get_env(:nerve, __MODULE__, [])[:req_options] || []

  defp cfg_get(cfg, key) when is_map(cfg), do: Map.get(cfg, key) || Map.get(cfg, to_string(key))
  defp cfg_get(cfg, key) when is_list(cfg), do: Keyword.get(cfg, key)

  defp blank_to_nil(value) when is_binary(value) do
    value
    |> String.trim()
    |> case do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_value), do: nil

  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(nil), do: true
  defp blank?(_value), do: false
end
