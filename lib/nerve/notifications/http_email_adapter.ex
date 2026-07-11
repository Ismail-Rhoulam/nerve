defmodule Nerve.Notifications.HTTPEmailAdapter do
  @moduledoc "Fail-closed HTTP adapter for the configured transactional email gateway."
  @behaviour Nerve.Notifications.EmailAdapter

  @impl true
  def deliver(address, payload) do
    config = Application.fetch_env!(:nerve, __MODULE__)

    case Req.post(config[:url],
           json: %{to: address, template: "handoff_created", data: payload},
           headers: [{"authorization", "Bearer #{config[:token]}"}],
           receive_timeout: 15_000
         ) do
      {:ok, %Req.Response{status: status}} when status in 200..299 -> :ok
      {:ok, %Req.Response{status: status, body: body}} -> {:error, {:http, status, body}}
      {:error, reason} -> {:error, reason}
    end
  end
end
