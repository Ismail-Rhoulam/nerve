defmodule NerveWeb.ProspectLiveTest do
  use NerveWeb.ConnCase, async: false
  use Oban.Testing, repo: Nerve.Repo

  alias Nerve.{Events, Outreach, Prospects, Scoring, Workflows}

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
    assert html =~ "Decision brief"
    assert html =~ "Act now"
    assert html =~ "Connection live"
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

  test "shows an operator snapshot and readable event timeline", %{
    conn: conn,
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, prospect} =
      Prospects.apply_scores(tenant, prospect, %{
        fit_score: 82,
        fit_band: "priority",
        warmth_score: 46
      })

    {:ok, prospect} =
      Prospects.update_lifecycle(tenant, prospect, %{connected: true, status: "warm"})

    {:ok, _event} =
      Events.append(%{
        tenant: tenant,
        prospect_ref: prospect.prospect_ref,
        event_type: "profile_view_received",
        payload: %{"direction" => "inbound", "viewer_degree" => "second"},
        fit_score: 82,
        warmth_score: 46
      })

    {:ok, _event} =
      Events.append(%{
        tenant: tenant,
        prospect_ref: prospect.prospect_ref,
        event_type: "reply_classified",
        payload: %{"classification" => "buying_intent"}
      })

    {:ok, _view, html} = live(conn, ~p"/prospects/#{prospect.id}")

    assert html =~ "Next action"
    assert html =~ "Draft outreach message"
    assert html =~ "Gates"
    assert html =~ "82/50"
    assert html =~ "46/40"
    assert html =~ "Signal footprint"
    assert html =~ "Event timeline"
    assert html =~ "Profile view received"
    assert html =~ "Reply classified as Buying intent."
    assert html =~ "Fit snapshot: 82"
    assert html =~ "Viewer degree: Second"
  end

  test "shows pending draft handoff on the prospect detail page", %{
    conn: conn,
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, prospect} =
      Prospects.apply_scores(tenant, prospect, %{
        fit_score: 82,
        fit_band: "priority",
        warmth_score: 55
      })

    {:ok, prospect} =
      Prospects.update_lifecycle(tenant, prospect, %{connected: true, status: "warm"})

    {:ok, draft} = Outreach.create_draft(tenant, prospect, "message", "Pending review")

    {:ok, view, html} = live(conn, ~p"/prospects/#{prospect.id}")

    assert html =~ "Pending approval"
    assert html =~ "Review the existing message draft"
    assert html =~ "Review draft"
    assert html =~ "Approval queue"
    assert has_element?(view, "a[href='/approvals/#{draft.id}']", "Review draft")

    render_click(view, "draft_message")

    assert length(Outreach.list_pending(tenant)) == 1
    assert render(view) =~ "Review the pending draft before creating another one."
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

  test "operator can mark a prospect SQL-ready for CRM handoff", %{
    conn: conn,
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, view, html} = live(conn, ~p"/prospects/#{prospect.id}")

    assert html =~ "CRM handoff"
    assert html =~ "Not handed off yet"

    view
    |> form("form[phx-submit='mark_sql_handoff']", %{
      "reason" => "budget_timing",
      "crm_system" => "hubspot",
      "external_crm_ref" => "HS-321"
    })
    |> render_submit()

    updated = Prospects.get!(tenant, prospect.id)
    assert updated.status == "sql"
    assert updated.external_crm_ref == "HS-321"

    html = render(view)
    assert html =~ "Ready for CRM sync"
    assert html =~ "HS-321"
    assert html =~ "sql handoff"
  end

  test "manual SQL handoff without CRM ref enqueues background CRM sync", %{
    conn: conn,
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, view, _html} = live(conn, ~p"/prospects/#{prospect.id}")

    view
    |> form("form[phx-submit='mark_sql_handoff']", %{
      "reason" => "budget_timing",
      "crm_system" => "hubspot",
      "external_crm_ref" => ""
    })
    |> render_submit()

    updated = Prospects.get!(tenant, prospect.id)
    assert updated.status == "sql"
    assert updated.crm_sync_status == "pending"

    assert_enqueued(
      worker: Nerve.CRM.SyncWorker,
      args: %{tenant_id: tenant.id, prospect_id: prospect.id}
    )
  end

  test "admin can sync an SQL prospect from the detail page", %{
    conn: conn,
    tenant: tenant,
    prospect: prospect
  } do
    admin = user_fixture(tenant, %{email: "admin-prospect@example.com", role: "admin"})
    conn = log_in_user(conn, tenant, admin)

    {:ok, sql} =
      Prospects.mark_sql_handoff(tenant, prospect, %{
        "reason" => "budget_timing",
        "crm_system" => "hubspot"
      })

    {:ok, view, html} = live(conn, ~p"/prospects/#{sql.id}")

    assert html =~ "Ready to sync"
    assert html =~ "Sync to CRM"

    render_click(view, "sync_crm")

    synced = Prospects.get!(tenant, sql.id)
    assert synced.crm_sync_status == "synced"
    assert synced.external_crm_ref =~ "HUB-"

    html = render(view)
    assert html =~ "Prospect synced to CRM."
    assert html =~ "Synced"
    assert html =~ synced.external_crm_ref
  end

  test "viewer can inspect a prospect but cannot mark SQL handoff", %{
    conn: conn,
    tenant: tenant,
    prospect: prospect
  } do
    viewer = user_fixture(tenant, %{email: "viewer-prospect@example.com", role: "viewer"})
    conn = log_in_user(conn, tenant, viewer)

    {:ok, view, html} = live(conn, ~p"/prospects/#{prospect.id}")

    assert html =~ "CRM handoff"
    assert html =~ "cannot mark CRM handoff"
    refute html =~ "Mark SQL-ready"

    render_submit(view, "mark_sql_handoff", %{
      "reason" => "budget_timing",
      "crm_system" => "hubspot",
      "external_crm_ref" => "HS-321"
    })

    assert Prospects.get!(tenant, prospect.id).status == "suspect"
    assert render(view) =~ "You do not have permission"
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
