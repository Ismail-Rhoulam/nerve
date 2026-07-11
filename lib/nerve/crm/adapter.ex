defmodule Nerve.CRM.Adapter do
  @moduledoc "Behaviour implemented by CRM providers."

  alias Nerve.Prospects.Prospect

  @callback sync(Prospect.t(), map()) :: {:ok, map()} | {:error, term()}
  @callback test_connection(map()) :: {:ok, map()} | {:error, term()}
end
