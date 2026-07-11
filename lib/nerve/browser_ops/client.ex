defmodule Nerve.BrowserOps.Client do
  @moduledoc """
  Req client to the localhost Node Playwright worker pool. Each `/execute` performs
  exactly one atomic action then frees the slot. Distinguishes the three responses:
  success / re-auth-required (200) from a genuine action failure (502, retryable).
  """

  @spec execute(String.t(), String.t(), map(), String.t(), boolean(), String.t() | nil) ::
          {:ok, map()} | {:error, term()}
  def execute(action, user_id, params, proxy_url, dry_run, idempotency_key \\ nil) do
    req = Req.new(base_url: pool_url(), receive_timeout: 90_000) |> Req.merge(req_options())

    body =
      %{
        action: action,
        user_id: user_id,
        params: params,
        proxy_url: proxy_url,
        dry_run: dry_run
      }
      |> maybe_put(:idempotency_key, idempotency_key)

    case Req.post(req, url: "/execute", json: body) do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: 422, body: body}} -> {:error, {:invalid_request, body}}
      {:ok, %Req.Response{status: 502, body: body}} -> {:error, {:action_failed, body}}
      {:ok, %Req.Response{status: status, body: body}} -> {:error, {:http, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  @spec metrics() :: {:ok, map()} | {:error, term()}
  def metrics do
    req = Req.new(base_url: pool_url(), receive_timeout: 5_000) |> Req.merge(req_options())

    case Req.get(req, url: "/metrics") do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: status, body: body}} -> {:error, {:http, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp pool_url, do: Application.fetch_env!(:nerve, :seams)[:browser_pool_url]
  defp req_options, do: Application.get_env(:nerve, Nerve.BrowserOps, [])[:req_options] || []
end
