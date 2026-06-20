defmodule Nerve.PIIGate do
  @moduledoc """
  The Elixir face of the PII Gate (.docs/03) — the one-way valve into Plane B.

  The authoritative three checks (schema allow-list → numeric banding → Presidio
  NER) run in the Python sidecar; this module is the only sanctioned way to reach
  it. It is **fail-closed**: if the gate rejects, errors, or is unreachable, the
  record is NOT written. `Nerve.Events` lists this module in `deps` and its Writer
  stays unexported, so the only compiling path into `events` passes through here.
  """
  use Boundary, deps: [Nerve], exports: []

  require Logger

  @doc """
  Screens a Plane B record. Returns the normalized record on pass, or a reason on
  reject. Any non-200 / transport failure is treated as a reject (fail-closed).
  """
  @spec screen(String.t(), map()) :: {:ok, map()} | {:reject, String.t()}
  def screen(event_type, record) when is_binary(event_type) and is_map(record) do
    req =
      Req.new(
        base_url: seam_url(),
        receive_timeout: 5_000,
        retry: :transient,
        max_retries: 2
      )
      |> Req.merge(req_options())

    case Req.post(req, url: "/gate/screen", json: %{event_type: event_type, record: record}) do
      {:ok, %Req.Response{status: 200, body: %{"ok" => true, "record" => safe}}} ->
        {:ok, safe}

      {:ok, %Req.Response{status: 422, body: %{"reason" => reason}}} ->
        Logger.warning("PII Gate rejected #{event_type}: #{reason}")
        {:reject, reason}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:reject, "gate error #{status}: #{inspect(body)}"}

      {:error, reason} ->
        # Fail-closed: never write to Plane B when the gate cannot vouch for safety.
        {:reject, "gate unreachable: #{inspect(reason)}"}
    end
  end

  defp seam_url, do: Application.fetch_env!(:nerve, :seams)[:pii_gate_url]
  defp req_options, do: Application.get_env(:nerve, __MODULE__, [])[:req_options] || []
end
