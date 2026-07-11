defmodule Nerve.BrowserOps.Client do
  @moduledoc """
  Req client to the localhost Node Playwright worker pool. Each `/execute` performs
  exactly one atomic action then frees the slot. Distinguishes the three responses:
  success / re-auth-required (200) from a genuine action failure (502, retryable).
  """

  @spec execute(
          String.t(),
          String.t(),
          String.t(),
          String.t(),
          String.t(),
          map(),
          String.t(),
          boolean()
        ) ::
          {:ok, map()} | {:error, term()}
  def execute(
        action,
        user_id,
        account_id,
        attempt_id,
        idempotency_key,
        params,
        proxy_url,
        dry_run
      ) do
    req = Req.new(base_url: pool_url(), receive_timeout: 90_000) |> Req.merge(req_options())

    body = %{
      action: action,
      user_id: user_id,
      linkedin_account_id: account_id,
      action_attempt_id: attempt_id,
      idempotency_key: idempotency_key,
      params: params,
      proxy_url: proxy_url,
      dry_run: dry_run
    }

    case Req.post(req, url: "/execute", json: body) do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: 409, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: 502, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: 422, body: body}} -> {:error, {:invalid_request, body}}
      {:ok, %Req.Response{status: status, body: body}} -> {:error, {:http, status, body}}
      {:error, reason} -> {:error, {:transport, reason}}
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

  def sync_inbox(account_id, proxy_url, max_threads \\ 25) do
    req = Req.new(base_url: pool_url(), receive_timeout: 90_000) |> Req.merge(req_options())

    case Req.post(req,
           url: "/inbox/sync",
           json: %{
             linkedin_account_id: account_id,
             proxy_url: proxy_url,
             max_threads: max_threads
           }
         ) do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: status, body: body}} -> {:error, {:http, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp pool_url, do: Application.fetch_env!(:nerve, :seams)[:browser_pool_url]
  defp req_options, do: Application.get_env(:nerve, Nerve.BrowserOps, [])[:req_options] || []
end
