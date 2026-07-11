defmodule Nerve.ScoringTest do
  @moduledoc "Fit/Warmth orchestration + the both-thresholds outreach gate (.docs/04)."
  use Nerve.DataCase, async: false

  alias Nerve.{Scoring, Prospects, Targeting}

  setup do
    tenant = tenant_fixture()

    {:ok, icp} =
      Targeting.create_icp(tenant, %{
        name: "Growth leaders",
        signals: %{"topics" => ["growth"]},
        fit_threshold: 70
      })

    %{tenant: tenant, icp: icp}
  end

  defp stub_fit(score, band) do
    Req.Test.stub(Nerve.Scoring.Client, fn conn ->
      Req.Test.json(conn, %{"fit_score" => score, "band" => band, "contributions" => %{}})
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

  test "score_fit sends tenant config and persists the immutable ICP decision basis", %{
    tenant: tenant,
    icp: icp
  } do
    prospect = prospect_fixture(tenant)

    Req.Test.stub(Nerve.Scoring.Client, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)
      assert request["weights"] == %{}
      assert request["thresholds"] == %{"qualification" => 70}
      assert request["exclusions"] == %{}
      Req.Test.json(conn, %{"fit_score" => 82, "band" => "priority", "contributions" => %{}})
    end)

    assert {:ok, scored} = Scoring.score_fit(tenant, prospect)
    assert scored.fit_score == 82
    assert scored.fit_band == "priority"
    assert scored.fit_icp_id == icp.id
    assert scored.fit_icp_version == 1
    assert scored.fit_threshold == 70
    assert Nerve.Events.count_since(tenant, "fit_scored", ~U[2000-01-01 00:00:00Z]) == 1
  end

  test "outreach needs BOTH thresholds AND a live connection", %{tenant: tenant} do
    prospect = prospect_fixture(tenant)

    # Fit high but not connected and cold warmth → not eligible.
    stub_fit(90, "priority")
    {:ok, p1} = Scoring.score_fit(tenant, prospect)
    refute Scoring.outreach_eligible?(p1)

    # Connect + warm, but the tenant threshold is 70 → eligible (both cross).
    {:ok, p2} = Prospects.update_lifecycle(tenant, p1, %{connected: true})
    stub_warmth(55, true, false)
    assert {:ok, %{eligible: true}} = Scoring.score_warmth(tenant, p2)
  end

  test "tenant-specific Fit thresholds independently gate identical scores", %{tenant: tenant} do
    second_tenant = tenant_fixture()

    {:ok, second_icp} =
      Targeting.create_icp(second_tenant, %{
        name: "Strict",
        signals: %{"topics" => ["growth"]},
        fit_threshold: 90,
        fit_weights: %{"role_match" => 50}
      })

    first = prospect_fixture(tenant)
    second = prospect_fixture(second_tenant)
    stub_fit(82, "priority")
    {:ok, first} = Scoring.score_fit(tenant, first)
    stub_fit(82, "standard")
    {:ok, second} = Scoring.score_fit(second_tenant, second, second_icp)

    {:ok, first} = Prospects.update_lifecycle(tenant, first, %{connected: true})
    {:ok, second} = Prospects.update_lifecycle(second_tenant, second, %{connected: true})
    stub_warmth(60, true, true)
    {:ok, %{prospect: first}} = Scoring.score_warmth(tenant, first)
    stub_warmth(60, true, true)
    {:ok, %{prospect: second}} = Scoring.score_warmth(second_tenant, second)

    assert Scoring.outreach_eligible?(first)
    refute Scoring.outreach_eligible?(second)
    assert second.fit_threshold == 90
    assert second.fit_icp_id == second_icp.id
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
