defmodule NerveWeb.ActionQueueLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.{Prospects, Workflows}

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
    assert html =~ "Draft outreach message"
    assert html =~ "Nora Connect"
    assert html =~ "Needs connection"
    assert html =~ "Start engagement sequence"
    assert html =~ "Not started"
    assert html =~ "Start"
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
        company_name: "Acme"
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
