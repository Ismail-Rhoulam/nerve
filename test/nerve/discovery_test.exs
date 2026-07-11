defmodule Nerve.DiscoveryTest do
  @moduledoc """
  Suspect discovery: ICP signals → worker harvest → LLM fit classification →
  import + Fit-score, with dedup and the daily source cap. Worker `/discover` and
  the scoring sidecar are stubbed; the PII gate + LLM use the suite's stubs.
  """
  use Nerve.DataCase, async: false

  alias Nerve.{Discovery, Events, Targeting, Prospects}

  setup do
    stub_scoring_fit(80, "priority")
    tenant = tenant_fixture()

    {:ok, icp} =
      Targeting.create_icp(tenant, %{
        name: "Growth leaders",
        targeting: %{"titles" => ["head of growth"]},
        signals: %{"post_urls" => ["https://www.linkedin.com/posts/abc"]},
        daily_source_cap: 25
      })

    %{tenant: tenant, icp: icp}
  end

  defp stub_scoring_fit(score, band) do
    Req.Test.stub(Nerve.Scoring.Client, fn conn ->
      Req.Test.json(conn, %{"fit_score" => score, "band" => band, "contributions" => %{}})
    end)
  end

  defp stub_discover(candidates) do
    Req.Test.stub(Nerve.Discovery.Client, fn conn ->
      Req.Test.json(conn, %{"ok" => true, "candidates" => candidates, "next_cursor" => nil})
    end)
  end

  defp candidate(slug) do
    %{
      "linkedin_url" => "https://www.linkedin.com/in/#{slug}",
      "full_name" => "Cand #{slug}",
      "headline" => "Head of Growth at Acme",
      "title" => "Head of Growth",
      "company" => "Acme",
      "location" => "Madrid, Spain",
      "signal" => %{
        "type" => "commented",
        "source_url" => "https://www.linkedin.com/posts/abc",
        "detail" => nil
      }
    }
  end

  test "discovers, fit-scores, and imports fresh suspects", %{tenant: t, icp: icp} do
    stub_discover([candidate("a"), candidate("b")])

    assert {:ok, %{imported: 2, skipped: 0}} = Discovery.run(t, icp)
    prospects = Prospects.list(t)
    assert length(prospects) == 2
    assert Enum.all?(prospects, &(&1.fit_score == 80))

    prospect = Enum.find(prospects, &(&1.full_name == "Cand a"))
    assert prospect.fit_features["source"] == "linkedin_signal"
    assert prospect.fit_features["signal_type"] == "commented"
    assert prospect.fit_features["source_band"] == "post"
    assert prospect.fit_features["discovery_reason"] == "commented_on_seed_post"
    assert prospect.engagement_post_url == "https://www.linkedin.com/posts/abc"
    assert prospect.engagement_post_source == "post:commented:commented_on_seed_post"
    assert prospect.engagement_post_observed_at

    history = Events.history(prospect.prospect_ref, limit: 10)
    imported = Enum.find(history, &(&1.event_type == "suspect_imported"))
    scored = Enum.find(history, &(&1.event_type == "fit_scored"))

    assert imported.payload["source"] == "linkedin_signal"
    assert imported.payload["signal_type"] == "commented"
    assert imported.payload["source_band"] == "post"
    assert imported.payload["discovery_reason"] == "commented_on_seed_post"

    assert scored.payload["signal_type"] == "commented"
    assert scored.payload["source_band"] == "post"
    assert scored.payload["discovery_reason"] == "commented_on_seed_post"
  end

  test "source_jobs turns ICP sources into concrete worker jobs", %{icp: icp} do
    assert [{"post_engagers", %{"post_url" => "https://www.linkedin.com/posts/abc"}}] =
             Discovery.source_jobs(icp)
  end

  test "dedups already-discovered prospects on a second run", %{tenant: t, icp: icp} do
    stub_discover([candidate("dup")])

    assert {:ok, %{imported: 1}} = Discovery.run(t, icp)
    assert {:ok, %{imported: 0, skipped: 1}} = Discovery.run(t, icp)
    assert length(Prospects.list(t)) == 1
  end

  test "respects the daily source cap", %{tenant: t} do
    {:ok, capped} =
      Targeting.create_icp(t, %{
        name: "Capped",
        signals: %{"topics" => ["revops"]},
        daily_source_cap: 1
      })

    stub_discover([candidate("x"), candidate("y"), candidate("z")])

    assert {:ok, %{imported: 1}} = Discovery.run(t, capped)
    assert length(Prospects.list(t)) == 1
  end
end
