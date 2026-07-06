defmodule Nerve.ScoringTest do
  @moduledoc "Fit/Warmth orchestration + the both-thresholds outreach gate (.docs/04)."
  use Nerve.DataCase, async: false

  alias Nerve.{Scoring, Prospects}

  setup do
    %{tenant: tenant_fixture()}
  end

  defp stub_fit(score, band, contributions \\ %{}) do
    Req.Test.stub(Nerve.Scoring.Client, fn conn ->
      Req.Test.json(conn, %{
        "fit_score" => score,
        "band" => band,
        "contributions" => contributions
      })
    end)
  end

  defp stub_warmth(score, eligible, priority) do
    Req.Test.stub(Nerve.Scoring.Client, fn conn ->
      Req.Test.json(conn, %{
        "warmth_score" => score,
        "decay_applied" => 0,
        "eligible" => eligible,
        "priority" => priority
      })
    end)
  end

  test "score_fit persists score+band and snapshots fit_scored", %{tenant: tenant} do
    prospect = prospect_fixture(tenant)

    stub_fit(82, "priority", %{
      "role_match" => 25,
      "company_size_in_band" => 15,
      "industry_match" => 0,
      "geo_lang_match" => 10,
      "activity_level" => 7,
      "intent_signals" => 14
    })

    assert {:ok, scored} = Scoring.score_fit(tenant, prospect)
    assert scored.fit_score == 82
    assert scored.fit_band == "priority"
    assert Nerve.Events.count_since(tenant, "fit_scored", ~U[2000-01-01 00:00:00Z]) == 1

    [event | _] = Nerve.Events.history(scored.prospect_ref, limit: 1)
    assert event.payload["fit_score_band"] == "80-100"
    assert event.payload["role_match"] == "high"
    assert event.payload["company_size_match"] == "medium"
    assert event.payload["industry_match"] == "none"
    assert event.payload["geo_lang_match"] == "medium"
    assert event.payload["activity_level"] == "low"
    assert event.payload["intent_signal_level"] == "medium"
  end

  test "outreach needs BOTH thresholds AND a live connection", %{tenant: tenant} do
    prospect = prospect_fixture(tenant)

    # Fit high but not connected and cold warmth → not eligible.
    stub_fit(90, "priority")
    {:ok, p1} = Scoring.score_fit(tenant, prospect)
    refute Scoring.outreach_eligible?(p1)

    # Connect + warm → eligible (both thresholds cross).
    {:ok, p2} = Prospects.update_lifecycle(tenant, p1, %{connected: true})
    stub_warmth(55, true, false)
    assert {:ok, %{eligible: true}} = Scoring.score_warmth(tenant, p2)

    [event | _] = Nerve.Events.history(p2.prospect_ref, limit: 1)
    assert event.event_type == "warmth_threshold_crossed"
    assert event.payload["warmth_score_band"] == "40-59"
    assert event.payload["warmth_eligible"] == true
    assert event.payload["priority"] == false
    assert event.payload["threshold_kind"] == "eligible"
  end

  test "high warmth but discard-Fit is NOT eligible (Fit buys no shortcut)", %{tenant: tenant} do
    prospect = prospect_fixture(tenant)
    stub_fit(30, "discard")
    {:ok, p1} = Scoring.score_fit(tenant, prospect)
    {:ok, p2} = Prospects.update_lifecycle(tenant, p1, %{connected: true})

    stub_warmth(80, true, true)
    assert {:ok, %{eligible: false}} = Scoring.score_warmth(tenant, p2)
  end
end
