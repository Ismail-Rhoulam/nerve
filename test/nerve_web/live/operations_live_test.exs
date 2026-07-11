defmodule NerveWeb.OperationsLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.{Outreach, Prospects, Workflows}

  setup %{conn: conn} do
    tenant = tenant_fixture(%{name: "Pilot Ops"})
    user = user_fixture(tenant, %{role: "admin"})

    %{
      conn: log_in_user(conn, tenant, user),
      tenant: tenant
    }
  end

  test "renders pilot health and operator blockers", %{conn: conn, tenant: tenant} do
    review_prospect = scored_prospect(tenant, "Nadia Review")
    {:ok, _draft} = Outreach.create_draft(tenant, review_prospect, "message", "Draft to review")

    paused_prospect = scored_prospect(tenant, "Omar Paused")
    {:ok, _state} = Workflows.start_from_queue(tenant, paused_prospect)
    {:ok, _paused} = Workflows.pause_from_queue(tenant, paused_prospect)

    failed_crm = sql_prospect(tenant, "Lina CRM")

    {:ok, _failed} =
      Prospects.record_crm_sync_failure(tenant, failed_crm, %{
        "crm_system" => "hubspot",
        "failure_kind" => "auth_failed",
        "crm_sync_error" => "Token expired"
      })

    {:ok, view, html} = live(conn, ~p"/operations")

    assert html =~ "Operations"
    assert html =~ "Daily pilot health"
    assert html =~ "Blocked"
    assert html =~ "Pending approvals"
    assert html =~ "Draft waiting for approval"
    assert html =~ "Review draft"
    assert html =~ "Workflow paused"
    assert html =~ "Open prospect"
    assert html =~ "CRM sync failed"
    assert html =~ "Token expired"
    assert html =~ "Lina CRM"
    assert html =~ "LinkedIn quota guardrails"
    assert html =~ "Workflow mix"
    assert html =~ "Recent CRM activity"

    html = render_click(view, "filter_blockers", %{"kind" => "crm"})
    assert html =~ "1 shown / 3 open"
    assert html =~ "CRM sync failed"
    refute html =~ "Draft waiting for approval"
    refute html =~ "Workflow paused"

    html = render_click(view, "filter_blockers", %{"kind" => "approval"})
    assert html =~ "1 shown / 3 open"
    assert html =~ "Draft waiting for approval"
    refute html =~ "CRM sync failed"

    html = render_click(view, "refresh")
    assert html =~ "Blocked"
    assert html =~ "Nadia Review"
  end

  test "admin can retry a failed CRM sync from operations", %{conn: conn, tenant: tenant} do
    failed_crm = sql_prospect(tenant, "Lina Retry")

    {:ok, _failed} =
      Prospects.record_crm_sync_failure(tenant, failed_crm, %{
        "crm_system" => "hubspot",
        "failure_kind" => "auth_failed",
        "crm_sync_error" => "Token expired"
      })

    {:ok, view, html} = live(conn, ~p"/operations")

    assert html =~ "CRM sync failed"
    assert html =~ "Retry CRM"

    html = render_click(view, "sync_crm", %{"id" => failed_crm.id})

    assert html =~ "Synced Lina Retry to CRM."
    refute html =~ "CRM sync failed"
    assert html =~ "No CRM sync work waiting."

    synced = Prospects.get!(tenant, failed_crm.id)
    assert synced.crm_sync_status == "synced"
    assert synced.external_crm_ref =~ "HUB-"
  end

  test "route is linked from the desktop shell", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/operations")

    assert html =~ ~s(href="/operations")
    assert html =~ "Operations"
  end

  defp scored_prospect(tenant, name) do
    prospect = prospect_fixture(tenant, %{full_name: name})

    {:ok, prospect} =
      Prospects.apply_scores(tenant, prospect, %{
        fit_score: 84,
        fit_band: "priority",
        warmth_score: 42
      })

    prospect
  end

  defp sql_prospect(tenant, name) do
    prospect = scored_prospect(tenant, name)

    {:ok, prospect} =
      Prospects.mark_sql_handoff(tenant, prospect, %{
        "reason" => "budget_timing",
        "crm_system" => "hubspot"
      })

    prospect
  end
end
