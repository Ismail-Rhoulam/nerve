defmodule Nerve.Discovery.Client do
  @moduledoc """
  Req client to the worker's `/discover` endpoint (the sourcing seam — same Node
  pool, but a SEPARATE sourcing identity + rotating proxy, never the warming
  session). Returns candidate public profiles; Elixir does all dedup/scoring.
  """

  @spec discover(String.t(), String.t(), String.t(), map(), pos_integer(), boolean()) ::
          {:ok, map()} | {:error, term()}
  def discover(method, session_id, proxy_url, params, max, dry_run \\ false) do
    req = Req.new(base_url: pool_url(), receive_timeout: 120_000) |> Req.merge(req_options())

    body = %{
      method: method,
      session_id: session_id,
      proxy_url: proxy_url,
      params: params,
      max: max,
      dry_run: dry_run
    }

    case Req.post(req, url: "/discover", json: body) do
      {:ok, %Req.Response{status: 200, body: %{"ok" => true} = b}} ->
        {:ok, b}

      {:ok, %Req.Response{status: 200, body: %{"ok" => false} = b}} ->
        {:error, {:reauth_required, b["session_health"]}}

      {:ok, %Req.Response{status: 422, body: b}} ->
        {:error, {:invalid_request, b}}

      {:ok, %Req.Response{status: 502, body: b}} ->
        {:error, {:action_failed, b}}

      {:ok, %Req.Response{status: s, body: b}} ->
        {:error, {:http, s, b}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp pool_url, do: Application.fetch_env!(:nerve, :seams)[:browser_pool_url]
  defp req_options, do: Application.get_env(:nerve, __MODULE__, [])[:req_options] || []
end
