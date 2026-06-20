defmodule Nerve.Discovery.Jobs.RunDiscovery do
  @moduledoc """
  Daily suspect-discovery sweep. For each active tenant + ICP, harvest up to the
  ICP's remaining daily source budget. Low-volume by design (surgical, .docs/05).
  Sourcing is read-only public harvesting on a separate identity — not a warming
  action — so it is cap-gated rather than window-gated.
  """
  use Oban.Worker, queue: :scoring, max_attempts: 3

  require Logger
  alias Nerve.{Tenancy, Targeting, Discovery}

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    for tenant <- Tenancy.list_active(),
        icp <- Targeting.list_active(tenant) do
      {:ok, summary} = Discovery.run(tenant, icp)
      Logger.info("discovery #{icp.id}: #{inspect(summary)}")
    end

    :ok
  end
end
