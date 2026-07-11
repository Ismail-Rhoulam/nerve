defmodule NerveWeb.ActionQueueLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.{Outreach, Prospects, Scheduler, Workflows}

  setup %{conn: conn} do
    tenant = tenant_fixture()
    user = user_fixture(tenant)

    %{
      conn: log_in_user(conn, tenant, user),
      tenant: tenant
    }
  end

  test "shows prioritized next actions and hides low-Fit prospects", %{
    conn: conn,
    tenant: tenant
  } do
    prospect(tenant, "Jane Ready", 82, 55, %{connected: true, status: "warm"})
    prospect(tenant, "Nora Connect", 90, 25)
    prospect(tenant, "Liam Low", 30, 80, %{connected: true})

    {:ok, _view, html} = live(conn, ~p"/queue")

    assert html =~ "Jane Ready"
    assert html =~ "Ready for outreach"
    assert html =~ "Act now"
    assert html =~ "Connection live"
    assert html =~ "Draft outreach message"
    assert html =~ "Nora Connect"
    assert html =~ "Needs connection"
    assert html =~ "Prepare"
    assert html =~ "Connection not accepted"
    assert html =~ "Start engagement sequence"
    assert html =~ "Not started"
    assert html =~ "Start"
    assert html =~ "LinkedIn actions left"
    assert html =~ "Safe to run"
    refute html =~ "Liam Low"
    refute html =~ "Do not spend LinkedIn actions"
  end

  test "starts a workflow from the queue", %{conn: conn, tenant: tenant} do
    prospect = prospect(tenant, "Nora Connect", 90, 25)

    {:ok, view, html} = live(conn, ~p"/queue")
    assert html =~ "Not started"

    view
    |> element(
      "button[phx-click='start_workflow'][phx-value-id='#{prospect.id}']",
      "Start"
    )
    |> render_click()

    state = Workflows.get_state(tenant, prospect.id)
    assert state.stage == "follow"

    html = render(view)
    assert html =~ "Running: Follow"
    assert html =~ "Pause"
    assert html =~ "Freeze"
    refute html =~ "start_workflow"
  end

  test "surfaces pending drafts as the next operator handoff", %{conn: conn, tenant: tenant} do
    prospect = prospect(tenant, "Jane Review", 82, 55, %{connected: true, status: "warm"})
    {:ok, draft} = Outreach.create_draft(tenant, prospect, "message", "Pending review")

    {:ok, view, html} = live(conn, ~p"/queue")

    assert html =~ "Jane Review"
    assert html =~ "Review message"
    assert html =~ "Review draft"
    assert html =~ "Open"
    assert has_element?(view, "a[href='/approvals/#{draft.id}']", "Review draft")

    refute has_element?(
             view,
             "button[phx-click='start_workflow'][phx-value-id='#{prospect.id}']"
           )
  end

  test "viewer can inspect queue but cannot start workflows", %{conn: conn, tenant: tenant} do
    prospect = prospect(tenant, "Nora Connect", 90, 25)
    viewer = user_fixture(tenant, %{email: "viewer-queue@example.com", role: "viewer"})
    conn = log_in_user(conn, tenant, viewer)

    {:ok, view, html} = live(conn, ~p"/queue")

    assert html =~ "Nora Connect"
    refute has_element?(view, "button[phx-click='start_workflow'][phx-value-id='#{prospect.id}']")

    render_click(view, "start_workflow", %{"id" => prospect.id})

    assert Workflows.get_state(tenant, prospect.id) == nil
    assert render(view) =~ "You do not have permission"
  end

  test "pauses and resumes a running workflow from the queue", %{conn: conn, tenant: tenant} do
    prospect = prospect(tenant, "Nora Connect", 90, 25)
    {:ok, _state} = Workflows.start_from_queue(tenant, prospect)

    {:ok, view, html} = live(conn, ~p"/queue")
    assert html =~ "Running: Follow"

    view
    |> element("button[phx-click='pause_workflow'][phx-value-id='#{prospect.id}']", "Pause")
    |> render_click()

    paused = Workflows.get_state(tenant, prospect.id)
    assert paused.paused
    assert paused.paused_reason == "operator_pause"

    html = render(view)
    assert html =~ "Paused: operator_pause"
    assert html =~ "Resume"

    view
    |> element("button[phx-click='resume_workflow'][phx-value-id='#{prospect.id}']", "Resume")
    |> render_click()

    resumed = Workflows.get_state(tenant, prospect.id)
    refute resumed.paused

    html = render(view)
    assert html =~ "Running: Follow"
    assert html =~ "Pause"
  end

  test "shows quota-paused starts when daily action budget is exhausted", %{
    conn: conn,
    tenant: tenant
  } do
    prospect = prospect(tenant, "Nora Connect", 90, 25)
    for _ <- 1..30, do: Scheduler.reserve(tenant.id, :like)

    {:ok, view, html} = live(conn, ~p"/queue")

    assert html =~ "Daily action quota reached"
    assert html =~ "Quota paused"
    refute has_element?(view, "button[phx-click='start_workflow'][phx-value-id='#{prospect.id}']")
  end

  test "freezes a running workflow from the queue", %{conn: conn, tenant: tenant} do
    prospect = prospect(tenant, "Nora Connect", 90, 25)
    {:ok, _state} = Workflows.start_from_queue(tenant, prospect)

    {:ok, view, html} = live(conn, ~p"/queue")
    assert html =~ "Nora Connect"

    view
    |> element("button[phx-click='freeze_workflow'][phx-value-id='#{prospect.id}']", "Freeze")
    |> render_click()

    assert Workflows.get_state(tenant, prospect.id).stage == "frozen"
    assert Prospects.get!(tenant, prospect.id).status == "frozen"

    html = render(view)
    refute html =~ "Nora Connect"
  end

  defp prospect(tenant, name, fit, warmth, lifecycle_attrs \\ %{}) do
    {:ok, prospect} =
      Prospects.import_suspect(tenant, %{
        full_name: name,
        linkedin_url: "https://www.linkedin.com/in/#{System.unique_integer([:positive])}",
        title: "Growth Lead",
        company_name: "Acme",
        fit_features: %{
          "seniority" => "director",
          "signal_type" => "pricing_post_engagement",
          "source_band" => "topic_thread",
          "discovery_reason" => "growth_stack_research"
        }
      })

    {:ok, prospect} =
      Prospects.apply_scores(tenant, prospect, %{
        fit_score: fit,
        fit_band: fit_band(fit),
        warmth_score: warmth
      })

    {:ok, prospect} = Prospects.update_lifecycle(tenant, prospect, lifecycle_attrs)
    prospect
  end

  defp fit_band(fit) when fit >= 70, do: "priority"
  defp fit_band(fit) when fit >= 50, do: "standard"
  defp fit_band(_fit), do: "discard"
end
