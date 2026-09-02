defmodule Nerve.Scoring do
  @moduledoc """
  Fit + Warmth scoring orchestration. Calls the localhost sidecar, writes scores
  back to Plane A, and snapshots them into Plane B. Holds the **core product rule**
  (.docs/04): outreach is eligible only when BOTH Fit and Warmth cross threshold —
  Fit buys queue priority, never a sequence shortcut.
  """
  use Boundary,
    deps: [Nerve, Nerve.Repo, Nerve.Tenancy, Nerve.Prospects, Nerve.Events, Nerve.Targeting],
    exports: [Client]

  alias Nerve.Scoring.Client
  alias Nerve.{Prospects, Events, Repo}
  alias Nerve.Prospects.Prospect
  alias Nerve.Tenancy.Tenant
  alias Nerve.Targeting
  alias Nerve.Targeting.ICP

  @default_fit_threshold 70
  @warmth_eligible_threshold 40

  @doc """
  Scores Fit for a prospect, persists score + band, and snapshots `fit_scored`.
  Fit is static — computed at intake, refreshed monthly (.docs/04 §1).
  """
  @spec score_fit(Tenant.t(), Prospect.t()) :: {:ok, Prospect.t()} | {:error, term()}
  def score_fit(%Tenant{} = tenant, %Prospect{} = prospect) do
    case Targeting.list_active(tenant) do
      [icp] -> score_fit(tenant, prospect, icp)
      [] -> {:error, :active_icp_required}
      _ -> {:error, :icp_selection_required}
    end
  end

  @doc "Scores Fit using a specific immutable ICP version and records that decision basis."
  @spec score_fit(Tenant.t(), Prospect.t(), ICP.t()) :: {:ok, Prospect.t()} | {:error, term()}
  def score_fit(%Tenant{} = tenant, %Prospect{} = prospect, %ICP{} = icp) do
    with {:ok, %{"fit_score" => score, "band" => band}} <-
           Client.fit(
             prospect.fit_features,
             icp.fit_weights,
             %{
               "qualification" => icp.fit_threshold
             },
             icp.exclusions
           ) do
      {:ok, updated} =
        Prospects.apply_scores(tenant, prospect, %{
          fit_score: score,
          fit_band: band,
          fit_icp_id: icp.id,
          fit_icp_version: icp.version,
          fit_threshold: icp.fit_threshold
        })

      Events.append(%{
        tenant: tenant,
        prospect_ref: prospect.prospect_ref,
        event_type: "fit_scored",
        payload: %{"band" => band, "icp_version" => "v#{icp.version}"},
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

      Repo.transaction(fn ->
        Repo.set_tenant!(tenant.id)

        with {:ok, updated} <-
               Prospects.apply_scores(tenant, prospect, %{
                 warmth_score: score,
                 last_event_at: DateTime.utc_now()
               }),
             eligible <- both_thresholds_cross?(updated),
             :ok <-
               maybe_record_warmth_crossing(
                 tenant,
                 prospect,
                 updated,
                 score,
                 warmth_eligible,
                 priority,
                 eligible,
                 was_eligible
               ) do
          %{prospect: updated, eligible: eligible, priority: priority}
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end
  end

  defp maybe_record_warmth_crossing(
         tenant,
         prospect,
         updated,
         score,
         warmth_eligible,
         priority,
         true,
         false
       ) do
    case Events.append(%{
           tenant: tenant,
           prospect_ref: prospect.prospect_ref,
           event_type: "warmth_threshold_crossed",
           payload: %{"warmth_eligible" => warmth_eligible, "priority" => priority},
           fit_score: updated.fit_score,
           warmth_score: score
         }) do
      {:ok, _event} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp maybe_record_warmth_crossing(
         _tenant,
         _prospect,
         _updated,
         _score,
         _warmth_eligible,
         _priority,
         _eligible,
         _was_eligible
       ),
       do: :ok

  @doc """
  THE core rule (.docs/04): outreach fires only when BOTH cross threshold —
  Fit meets the recorded ICP threshold AND Warmth ≥ 40 AND connected. Fit never
  buys a sequence shortcut; it only buys queue priority.
  """
  @spec outreach_eligible?(Prospect.t()) :: boolean()
  def outreach_eligible?(%Prospect{} = prospect), do: both_thresholds_cross?(prospect)

  defp both_thresholds_cross?(%Prospect{} = p) do
    (p.fit_score || 0) >= (p.fit_threshold || @default_fit_threshold) and
      (p.warmth_score || 0) >= @warmth_eligible_threshold and
      p.connected
  end

  defp pending_days(%Prospect{connection_sent_at: nil}), do: nil
  defp pending_days(%Prospect{connected: true}), do: nil

  defp pending_days(%Prospect{connection_sent_at: sent_at}) do
    DateTime.diff(DateTime.utc_now(), sent_at, :day)
  end
end
