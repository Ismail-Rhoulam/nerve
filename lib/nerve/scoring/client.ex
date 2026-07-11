defmodule Nerve.Scoring.Client do
  @moduledoc """
  Req client to the localhost Python scoring sidecar. The sidecar is stateless and
  never touches the DB — only Elixir writes scores back (.docs/01). Contract matches
  the deployed sidecar exactly: `/score/fit` and `/score/warmth`.
  """

  @spec fit(map(), map() | nil, map() | nil, map() | nil) :: {:ok, map()} | {:error, term()}
  def fit(features, weights \\ nil, thresholds \\ nil, exclusions \\ nil) do
    body =
      %{features: features}
      |> maybe_put(:weights, weights)
      |> maybe_put(:thresholds, thresholds)
      |> maybe_put(:exclusions, exclusions)

    post("/score/fit", body)
  end

  @spec warmth([map()], DateTime.t(), boolean(), integer() | nil) ::
          {:ok, map()} | {:error, term()}
  def warmth(events, %DateTime{} = now, connected, pending_days) do
    post("/score/warmth", %{
      events: events,
      now: DateTime.to_iso8601(now),
      connected: connected,
      pending_days: pending_days
    })
  end

  defp post(path, body) do
    req =
      Req.new(base_url: seam_url(), receive_timeout: 3_000, retry: :transient, max_retries: 2)
      |> Req.merge(req_options())

    case Req.post(req, url: path, json: body) do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: status, body: body}} -> {:error, {:http, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp maybe_put(map, _k, nil), do: map
  defp maybe_put(map, k, v), do: Map.put(map, k, v)

  defp seam_url, do: Application.fetch_env!(:nerve, :seams)[:scoring_url]
  defp req_options, do: Application.get_env(:nerve, __MODULE__, [])[:req_options] || []
end
