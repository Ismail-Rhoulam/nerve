defmodule Nerve.CRM.MockAdapter do
  @moduledoc "Deterministic local CRM adapter for dev, demos, and tests."
  @behaviour Nerve.CRM.Adapter

  alias Nerve.Prospects.Prospect

  @impl true
  def sync(%Prospect{} = prospect, attrs) do
    if truthy?(attrs["force_failure"]) do
      {:error, :crm_unavailable}
    else
      crm_system = attrs["crm_system"] || prospect.crm_system || "mock"
      action = if blank?(prospect.external_crm_ref), do: "created", else: "updated"

      {:ok,
       %{
         "crm_action" => action,
         "external_crm_ref" =>
           attrs["external_crm_ref"] || prospect.external_crm_ref || crm_ref(crm_system, prospect)
       }}
    end
  end

  @impl true
  def test_connection(_config) do
    {:ok, %{message: "Mock CRM connector reachable."}}
  end

  defp crm_ref(crm_system, %Prospect{id: id}) do
    prefix =
      crm_system
      |> to_string()
      |> String.replace(~r/[^a-zA-Z0-9]/, "")
      |> String.upcase()
      |> String.slice(0, 3)

    "#{prefix}-#{String.slice(id, 0, 8)}"
  end

  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(nil), do: true
  defp blank?(_value), do: false

  defp truthy?(value) when value in [true, "true", "1", 1], do: true
  defp truthy?(_value), do: false
end
