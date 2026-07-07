defmodule Nerve.Scoring.Jobs.RecomputeWarmth do
  @moduledoc """
  Cron worker (every 15 min) that recomputes Warmth for active prospects so decay
  is applied even when no new event arrives — a six-week-old like must stop being
  warmth (.docs/04 §2). Threshold crossings are snapshotted by `Scoring.score_warmth`.
  Pilot scale (one tenant, ~200 prospects) runs inline; this fans out per tenant later.
  """
  use Oban.Worker, queue: :scoring, max_attempts: 3

  require Logger
  alias Nerve.{Tenancy, Prospects, Scoring}

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    for tenant <- Tenancy.list_active() do
      tenant
      |> Prospects.actionable()
      |> Enum.each(fn prospect ->
        case Scoring.score_warmth(tenant, prospect) do
          {:ok, _} ->
            :ok

          {:error, reason} ->
            Logger.warning("warmth recompute failed for #{prospect.id}: #{inspect(reason)}")
        end
      end)
    end

    :ok
  end
end
