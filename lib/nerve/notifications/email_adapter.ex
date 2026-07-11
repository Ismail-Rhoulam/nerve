defmodule Nerve.Notifications.EmailAdapter do
  @moduledoc "Provider boundary for retryable handoff email delivery."

  @callback deliver(binary(), map()) :: :ok | {:error, term()}
end
