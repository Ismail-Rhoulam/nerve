defmodule NerveWeb.HandoffsLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.Handoffs

  setup %{conn: conn} do
    tenant = tenant_fixture()
    user = user_fixture(tenant, %{role: "admin"})
    %{conn: log_in_user(conn, tenant, user), tenant: tenant, user: user}
  end

  test "creates a versioned configurable handoff signal", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/handoffs")

    html =
      render_submit(view, "save", %{
        "signal" => %{
          "name" => "Meeting requested",
          "description" => "Prospect asks to schedule a meeting",
          "examples" => "can we schedule a meeting\nsend me your calendar",
          "phrases" => "schedule a meeting",
          "intents" => "meeting_request",
          "categories" => "buying_intent",
          "assignee_user_id" => ctx.user.id,
          "confidence_threshold" => "0.85",
          "severity" => "high",
          "email" => "true"
        }
      })

    assert html =~ "Handoff signal version saved."
    assert html =~ "Meeting requested"

    [signal] = Handoffs.list_active_signals(ctx.tenant)
    assert signal.assignee_user_id == ctx.user.id
    assert signal.examples == ["can we schedule a meeting", "send me your calendar"]
    assert signal.confidence_threshold == 0.85
  end
end
