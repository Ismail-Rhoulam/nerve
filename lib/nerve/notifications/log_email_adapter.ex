defmodule Nerve.Notifications.LogEmailAdapter do
  @moduledoc "Development adapter that records delivery without exposing the address."
  @behaviour Nerve.Notifications.EmailAdapter
  require Logger

  @impl true
  def deliver(_address, payload) do
    Logger.info("handoff email accepted case=#{payload.handoff_case_id}")
    :ok
  end
end
