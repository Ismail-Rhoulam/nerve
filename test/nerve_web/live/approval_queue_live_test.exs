defmodule NerveWeb.ApprovalQueueLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.{Outreach, Prospects, Workflows}

  setup %{conn: conn} do
    tenant = tenant_fixture()
    user = user_fixture(tenant, %{role: "reviewer"})

    prospect =
      prospect_fixture(tenant, %{
        full_name: "Jane Review",
        title: "VP Growth",
        company_name: "Acme Labs"
      })

    {:ok, prospect} =
      Prospects.apply_scores(tenant, prospect, %{
        fit_score: 82,
        fit_band: "priority",
        warmth_score: 54
      })

    {:ok, prospect} = Prospects.update_lifecycle(tenant, prospect, %{connected: true})

    %{
      conn: log_in_user(conn, tenant, user),
      tenant: tenant,
      user: user,
      prospect: prospect
    }
  end

  test "lists pending drafts with prospect context", %{
    conn: conn,
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, _draft} = Outreach.create_draft(tenant, prospect, "message", "Hi Jane from the LLM")

    {:ok, _view, html} = live(conn, ~p"/approvals")

    assert html =~ "1 pending"
    assert html =~ "Jane Review"
    assert html =~ "VP Growth"
    assert html =~ "Acme Labs"
    assert html =~ "Hi Jane from the LLM"
    assert html =~ "Review"
    assert html =~ "Open prospect"
  end

  test "reject moves a pending draft out of the queue", %{
    conn: conn,
    tenant: tenant,
    user: user,
    prospect: prospect
  } do
    {:ok, draft} = Outreach.create_draft(tenant, prospect, "comment", "Useful comment")

    {:ok, view, _html} = live(conn, ~p"/approvals")

    view
    |> element("button[phx-click='reject'][phx-value-id='#{draft.id}']", "Reject")
    |> render_click()

    rejected = Outreach.get_draft!(tenant, draft.id)
    assert rejected.status == "rejected"
    assert rejected.approved_by == user.id
    assert Outreach.list_pending(tenant) == []
  end

  test "approve edits the message and resumes a paused workflow", %{
    conn: conn,
    tenant: tenant,
    user: user,
    prospect: prospect
  } do
    stub_browser_ok()

    {:ok, _state} = Workflows.ensure_state(tenant, prospect)

    step(tenant, prospect.id)
    step(tenant, prospect.id)
    step(tenant, prospect.id)
    step(tenant, prospect.id)
    step(tenant, prospect.id)

    paused = Workflows.get_state(tenant, prospect.id)
    assert paused.paused

    draft = Outreach.get_draft!(tenant, paused.pending_draft_id)

    {:ok, view, _html} = live(conn, ~p"/approvals")

    view
    |> form("#approve-#{draft.id}", %{"body" => "Approved from the UI"})
    |> render_submit()

    approved = Outreach.get_draft!(tenant, draft.id)
    assert approved.status == "approved"
    assert approved.body == "Approved from the UI"
    assert approved.approved_by == user.id

    resumed = Workflows.get_state(tenant, prospect.id)
    refute resumed.paused
    assert resumed.stage == "outreach_send"
  end

  test "approve decrements the pending count exactly once for the acting approver", %{
    conn: conn,
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, first} = Outreach.create_draft(tenant, prospect, "message", "First draft")
    {:ok, _second} = Outreach.create_draft(tenant, prospect, "message", "Second draft")

    {:ok, view, html} = live(conn, ~p"/approvals")

    assert html =~ "2 pending"

    view
    |> form("#approve-#{first.id}", %{"body" => "Approved first draft"})
    |> render_submit()

    html = render(view)

    assert html =~ "1 pending"
    refute html =~ "First draft"
    assert html =~ "Second draft"
  end

  test "detail page can approve a draft", %{
    conn: conn,
    tenant: tenant,
    user: user,
    prospect: prospect
  } do
    {:ok, draft} = Outreach.create_draft(tenant, prospect, "message", "Detailed draft")

    {:ok, view, html} = live(conn, ~p"/approvals/#{draft.id}")

    assert html =~ "Jane Review"
    assert html =~ "Detailed draft"
    assert html =~ "Review signals"
    assert html =~ "Decision"
    assert html =~ "Act now"
    assert html =~ "Connection live"
    assert html =~ "Recent signals"
    assert html =~ "Words"
    assert html =~ "Question"

    view
    |> form("#approve-#{draft.id}", %{"body" => "Detailed approval"})
    |> render_submit()

    assert_redirect(view, ~p"/prospects/#{prospect.id}")

    approved = Outreach.get_draft!(tenant, draft.id)
    assert approved.status == "approved"
    assert approved.body == "Detailed approval"
    assert approved.approved_by == user.id
  end

  test "detail page can save edits without approving the draft", %{
    conn: conn,
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, draft} = Outreach.create_draft(tenant, prospect, "message", "Draft to save")

    {:ok, view, _html} = live(conn, ~p"/approvals/#{draft.id}")

    html =
      view
      |> form("#approve-#{draft.id}", %{
        "body" => "  Saved but not approved  ",
        "intent" => "save"
      })
      |> render_submit()

    saved = Outreach.get_draft!(tenant, draft.id)
    assert saved.status == "pending"
    assert saved.body == "Saved but not approved"
    assert html =~ "Saved but not approved"
  end

  test "detail page blocks approval when the prospect is terminal", %{
    conn: conn,
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, terminal} = Prospects.update_lifecycle(tenant, prospect, %{status: "sql"})
    {:ok, draft} = Outreach.create_draft(tenant, terminal, "message", "Terminal draft")

    {:ok, view, html} = live(conn, ~p"/approvals/#{draft.id}")

    assert html =~ "Approval blocked: prospect is already SQL."

    view
    |> form("#approve-#{draft.id}", %{"body" => "Should stay pending"})
    |> render_submit()

    assert Outreach.get_draft!(tenant, draft.id).status == "pending"
  end

  test "detail editor updates review signals while the draft is edited", %{
    conn: conn,
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, draft} = Outreach.create_draft(tenant, prospect, "message", "Short draft")

    {:ok, view, html} = live(conn, ~p"/approvals/#{draft.id}")

    assert html =~ "Missing"

    html =
      view
      |> form("#approve-#{draft.id}", %{"body" => "Hi Jane, can we compare growth signals?"})
      |> render_change()

    assert html =~ "Present"
    assert html =~ "Ready"
    assert html =~ "7"
  end

  test "operator can inspect but cannot approve a draft", %{
    conn: conn,
    tenant: tenant,
    prospect: prospect
  } do
    operator = user_fixture(tenant, %{email: "operator-review@example.com", role: "operator"})
    conn = log_in_user(conn, tenant, operator)
    {:ok, draft} = Outreach.create_draft(tenant, prospect, "message", "Needs reviewer")

    {:ok, view, html} = live(conn, ~p"/approvals/#{draft.id}")

    assert html =~ "your role cannot save, approve, or reject"

    view
    |> form("#approve-#{draft.id}", %{"body" => "Operator should not approve"})
    |> render_submit()

    assert Outreach.get_draft!(tenant, draft.id).status == "pending"
  end

  defp stub_browser_ok do
    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      Req.Test.json(conn, %{
        "ok" => true,
        "session_health" => "ok",
        "result" => %{},
        "events" => []
      })
    end)
  end

  defp step(tenant, prospect_id) do
    state = Workflows.get_state(tenant, prospect_id)
    prospect = Prospects.get!(tenant, prospect_id)
    :ok = Workflows.run_step(tenant, prospect, state)
  end
end
