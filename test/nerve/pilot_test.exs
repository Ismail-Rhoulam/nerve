defmodule Nerve.PilotTest do
  @moduledoc "The operator loop over the real schema (.docs/07): intake+score, log inbound, funnel."
  use Nerve.DataCase, async: false

  alias Nerve.{Pilot, Scoring, Targeting}

  @epoch ~U[2000-01-01 00:00:00Z]

  setup do
    stub_scoring()
    tenant = tenant_fixture()

    {:ok, _icp} =
      Targeting.create_icp(tenant, %{
        name: "Pilot ICP",
        signals: %{"topics" => ["growth"]},
        fit_threshold: 70
      })

    %{tenant: tenant}
  end

  # Combined stub for both /score/fit and /score/warmth.
  defp stub_scoring do
    Req.Test.stub(Nerve.Scoring.Client, fn conn ->
      case conn.request_path do
        "/score/fit" ->
          Req.Test.json(conn, %{"fit_score" => 80, "band" => "priority", "contributions" => %{}})

        "/score/warmth" ->
          Req.Test.json(conn, %{
            "warmth_score" => 50,
            "decay_applied" => 0,
            "eligible" => true,
            "priority" => false
          })
      end
    end)
  end

  test "import_and_score fit-scores a fresh suspect", %{tenant: t} do
    {:ok, prospect} =
      Pilot.import_and_score(t, %{
        full_name: "Dana Lee",
        linkedin_url: "https://linkedin.com/in/dana-lee",
        fit_features: %{"role_match" => 1, "seniority" => "c_level"}
      })

    assert prospect.fit_score == 80
    assert prospect.fit_band == "priority"
  end

  test "logging connection_accepted connects the prospect and crosses threshold", %{tenant: t} do
    {:ok, prospect} =
      Pilot.import_and_score(t, %{linkedin_url: "https://linkedin.com/in/x", fit_features: %{}})

    {:ok, %{prospect: updated, eligible: eligible}} =
      Pilot.log_inbound(t, prospect, "connection_accepted")

    assert updated.connected
    assert updated.warmth_score == 50
    # Fit 80 + Warmth 50 + connected ⇒ both thresholds cross.
    assert eligible
    assert Scoring.outreach_eligible?(updated)
  end

  test "funnel_metrics reads the Day-14 success bar from the event log", %{tenant: t} do
    {:ok, p} =
      Pilot.import_and_score(t, %{linkedin_url: "https://linkedin.com/in/y", fit_features: %{}})

    {:ok, _} = Pilot.log_inbound(t, p, "connection_accepted")

    metrics = Pilot.funnel_metrics(t, @epoch)
    assert metrics.suspects_imported >= 1
    assert metrics.connections_accepted >= 1
    assert metrics.account_warnings == 0
  end
end
