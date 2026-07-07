defmodule NerveWeb.ProspectLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.{Prospects, Scoring, Workflows}

  setup %{conn: conn} do
    tenant = tenant_fixture()
    user = user_fixture(tenant)

    prospect =
      prospect_fixture(tenant, %{
        full_name: "Jane Signal",
        title: "Head of Growth",
        company_name: "Signal Labs"
      })

    %{
      conn: log_in_user(conn, tenant, user),
      tenant: tenant,
      prospect: prospect
    }
  end

  test "shows the latest Fit and Warmth scoring explanations", %{
    conn: conn,
    tenant: tenant,
    prospect: prospect
  } do
    stub_fit(84, "priority", %{
      "role_match" => 25,
      "company_size_in_band" => 15,
      "industry_match" => 0,
      "geo_lang_match" => 10,
      "activity_level" => 7,
      "intent_signals" => 14
    })

    {:ok, scored} = Scoring.score_fit(tenant, prospect)
    {:ok, connected} = Prospects.update_lifecycle(tenant, scored, %{connected: true})

    stub_warmth(55, true, false)
    assert {:ok, %{prospect: warmed, eligible: true}} = Scoring.score_warmth(tenant, connected)

    {:ok, _view, html} = live(conn, ~p"/prospects/#{warmed.id}")

    assert html =~ "Jane Signal"
    assert html =~ "Fit explanation"
    assert html =~ "Score band"
    assert html =~ "80-100"
    assert html =~ "Role"
    assert html =~ "high"
    assert html =~ "Company size"
    assert html =~ "medium"
    assert html =~ "Industry"
    assert html =~ "none"
    assert html =~ "Warmth explanation"
    assert html =~ "40-59"
    assert html =~ "Threshold"
    assert html =~ "eligible"
  end

  test "shows why a discovered prospect entered the workspace", %{conn: conn, tenant: tenant} do
    {:ok, prospect} =
      Prospects.import_suspect(tenant, %{
        full_name: "Casey Signal",
        linkedin_url: "https://www.linkedin.com/in/casey-signal",
        company_name: "Signal Labs",
        title: "Head of Growth",
        fit_features: %{
          "role_match" => 1,
          "company_size_in_band" => 1,
          "industry_match" => 1,
          "geo_lang_match" => 1,
          "seniority" => "director",
          "activity_level" => 1,
          "intent_signals" => 0.7,
          "source" => "linkedin_signal",
          "signal_type" => "commented",
          "source_band" => "post",
          "discovery_reason" => "commented_on_seed_post"
        },
        source_payload: %{
          "source" => "linkedin_signal",
          "signal_type" => "commented",
          "source_band" => "post",
          "discovery_reason" => "commented_on_seed_post"
        }
      })

    stub_fit(84, "priority", %{})
    {:ok, scored} = Scoring.score_fit(tenant, prospect)

    {:ok, _view, html} = live(conn, ~p"/prospects/#{scored.id}")

    assert html =~ "Discovery source"
    assert html =~ "Linkedin signal"
    assert html =~ "Commented"
    assert html =~ "Post"
    assert html =~ "Commented on seed post"
  end

  test "shows the workflow audit trail", %{
    conn: conn,
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, prospect} =
      Prospects.apply_scores(tenant, prospect, %{
        fit_score: 82,
        fit_band: "priority",
        warmth_score: 25
      })

    {:ok, _state} = Workflows.start_from_queue(tenant, prospect)
    {:ok, _state} = Workflows.pause_from_queue(tenant, prospect)
    {:ok, _state} = Workflows.resume_from_queue(tenant, prospect)
    {:ok, _state} = Workflows.freeze_from_queue(tenant, prospect)

    {:ok, _view, html} = live(conn, ~p"/prospects/#{prospect.id}")

    assert html =~ "Workflow audit"
    assert html =~ "Started"
    assert html =~ "Paused"
    assert html =~ "Resumed"
    assert html =~ "Frozen"
    assert html =~ "Stage: Frozen"
    assert html =~ "Reason: operator_pause"
    assert html =~ "Reason: operator_freeze"
  end

  defp stub_fit(score, band, contributions) do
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
end
