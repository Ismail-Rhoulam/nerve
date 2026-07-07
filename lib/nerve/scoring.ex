defmodule Nerve.Scoring do
  @moduledoc """
  Fit + Warmth scoring orchestration. Calls the localhost sidecar, writes scores
  back to Plane A, and snapshots them into Plane B. Holds the **core product rule**
  (.docs/04): outreach is eligible only when BOTH Fit and Warmth cross threshold —
  Fit buys queue priority, never a sequence shortcut.
  """
  use Boundary,
    deps: [Nerve, Nerve.Repo, Nerve.Tenancy, Nerve.Prospects, Nerve.Events],
    exports: [Client]

  alias Nerve.Scoring.Client
  alias Nerve.{Prospects, Events}
  alias Nerve.Prospects.Prospect
  alias Nerve.Tenancy.Tenant

  @fit_spend_threshold 50
  @warmth_eligible_threshold 40

  @doc """
  Scores Fit for a prospect, persists score + band, and snapshots `fit_scored`.
  Fit is static — computed at intake, refreshed monthly (.docs/04 §1).
  """
  @spec score_fit(Tenant.t(), Prospect.t()) :: {:ok, Prospect.t()} | {:error, term()}
  def score_fit(%Tenant{} = tenant, %Prospect{} = prospect) do
    with {:ok, %{"fit_score" => score, "band" => band} = result} <-
           Client.fit(prospect.fit_features) do
      {:ok, updated} =
        Prospects.apply_scores(tenant, prospect, %{fit_score: score, fit_band: band})

      Events.append(%{
        tenant: tenant,
        prospect_ref: prospect.prospect_ref,
        event_type: "fit_scored",
        payload: fit_payload(prospect, score, band, result["contributions"] || %{}),
        fit_score: score,
        warmth_score: prospect.warmth_score
      })

      {:ok, updated}
    end
  end

  @doc """
  Recomputes Warmth from the prospect's event history (with decay), persists it,
  and snapshots `warmth_threshold_crossed` the first time the prospect becomes
  outreach-eligible. Returns the updated prospect plus the threshold flags.
  """
  @spec score_warmth(Tenant.t(), Prospect.t()) ::
          {:ok, %{prospect: Prospect.t(), eligible: boolean(), priority: boolean()}}
          | {:error, term()}
  def score_warmth(%Tenant{} = tenant, %Prospect{} = prospect) do
    # Warmth is earned by the PROSPECT's reciprocal actions, not by ours. The event
    # catalog reuses some type names for both directions (we `followed` them vs they
    # `followed` us), so we count only inbound-tagged events — our outbound actions
    # never inflate warmth.
    events =
      prospect.prospect_ref
      |> Events.history(limit: 500)
      |> Enum.filter(&(Map.get(&1.payload, "direction") == "inbound"))
      |> Enum.map(&%{event_type: &1.event_type, occurred_at: DateTime.to_iso8601(&1.occurred_at)})

    pending_days = pending_days(prospect)

    with {:ok, %{"warmth_score" => score, "eligible" => warmth_eligible, "priority" => priority}} <-
           Client.warmth(events, DateTime.utc_now(), prospect.connected, pending_days) do
      was_eligible = outreach_eligible?(prospect)

      {:ok, updated} =
        Prospects.apply_scores(tenant, prospect, %{
          warmth_score: score,
          last_event_at: DateTime.utc_now()
        })

      eligible = both_thresholds_cross?(updated)

      if eligible and not was_eligible do
        Events.append(%{
          tenant: tenant,
          prospect_ref: prospect.prospect_ref,
          event_type: "warmth_threshold_crossed",
          payload: warmth_payload(score, warmth_eligible, priority),
          fit_score: updated.fit_score,
          warmth_score: score
        })
      end

      {:ok, %{prospect: updated, eligible: eligible, priority: priority}}
    end
  end

  @doc """
  THE core rule (.docs/04): outreach fires only when BOTH cross threshold —
  Fit ≥ 50 (worth spending actions on) AND Warmth ≥ 40 AND connected. Fit never
  buys a sequence shortcut; it only buys queue priority.
  """
  @spec outreach_eligible?(Prospect.t()) :: boolean()
  def outreach_eligible?(%Prospect{} = prospect), do: both_thresholds_cross?(prospect)

  defp both_thresholds_cross?(%Prospect{} = p) do
    (p.fit_score || 0) >= @fit_spend_threshold and
      (p.warmth_score || 0) >= @warmth_eligible_threshold and
      p.connected
  end

  defp pending_days(%Prospect{connection_sent_at: nil}), do: nil
  defp pending_days(%Prospect{connected: true}), do: nil

  defp pending_days(%Prospect{connection_sent_at: sent_at}) do
    DateTime.diff(DateTime.utc_now(), sent_at, :day)
  end

  defp fit_payload(%Prospect{} = prospect, score, band, contributions) do
    features = prospect.fit_features || %{}

    %{
      "band" => band,
      "fit_band" => band,
      "fit_score_band" => score_band(score),
      "role_match" => contribution_band(contributions["role_match"]),
      "company_size_match" => contribution_band(contributions["company_size_in_band"]),
      "industry_match" => contribution_band(contributions["industry_match"]),
      "geo_lang_match" => contribution_band(contributions["geo_lang_match"]),
      "seniority_band" => to_string(features["seniority"] || "unknown"),
      "activity_level" => contribution_band(contributions["activity_level"]),
      "intent_signal_level" => contribution_band(contributions["intent_signals"]),
      "signal_type" => label(features["signal_type"]),
      "source_band" => label(features["source_band"]),
      "discovery_reason" => label(features["discovery_reason"])
    }
  end

  defp warmth_payload(score, warmth_eligible, priority) do
    %{
      "warmth_score_band" => score_band(score),
      "warmth_eligible" => warmth_eligible,
      "priority" => priority,
      "threshold_kind" => if(priority, do: "priority", else: "eligible")
    }
  end

  defp contribution_band(value) when is_number(value) do
    cond do
      value <= 0 -> "none"
      value < 8 -> "low"
      value < 16 -> "medium"
      true -> "high"
    end
  end

  defp contribution_band(_), do: "unknown"

  defp score_band(score) when is_integer(score) and score < 40, do: "0-39"
  defp score_band(score) when is_integer(score) and score < 60, do: "40-59"
  defp score_band(score) when is_integer(score) and score < 80, do: "60-79"
  defp score_band(score) when is_integer(score), do: "80-100"
  defp score_band(_), do: "unknown"

  defp label(nil), do: "unknown"

  defp label(value) do
    value
    |> to_string()
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "_")
    |> String.trim("_")
    |> case do
      "" -> "unknown"
      label -> label
    end
  end
end
