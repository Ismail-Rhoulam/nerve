defmodule Nerve.WorkflowsTest do
  @moduledoc """
  The OTP workflow engine (.docs/02, .docs/04 §3): strict sequence, never skip a cold
  profile, pause at the message-approval gate, resume only on human approval.
  """
  use Nerve.DataCase, async: false

  alias Nerve.{Workflows, Prospects, Outreach}

  setup do
    stub_browser_ok()
    tenant = tenant_fixture()
    %{tenant: tenant, user: user_fixture(tenant), prospect: prospect_fixture(tenant)}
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

  # Runs the current stage with fresh state + prospect, returns the new stage.
  defp step(t, prospect_id) do
    state = Workflows.get_state(t, prospect_id)
    prospect = Prospects.get!(t, prospect_id)
    :ok = Workflows.run_step(t, prospect, state)
    Workflows.get_state(t, prospect_id).stage
  end

  test "advances strictly follow → like → connect → wait_warmth", %{tenant: t, prospect: p} do
    {:ok, state} = Workflows.ensure_state(t, p)
    assert state.stage == "follow"
    assert step(t, p.id) == "like"
    assert step(t, p.id) == "connect"
    assert step(t, p.id) == "wait_warmth"
  end

  test "never skips a cold profile ahead to outreach", %{tenant: t, prospect: p} do
    {:ok, _} = Workflows.ensure_state(t, p)
    step(t, p.id)
    step(t, p.id)
    assert step(t, p.id) == "wait_warmth"
    # Cold (Fit/Warmth/connected all unmet) → stays parked at wait_warmth.
    assert step(t, p.id) == "wait_warmth"
  end

  test "an eligible prospect reaches outreach, pauses, and resumes only on approval", %{
    tenant: t,
    user: u,
    prospect: p
  } do
    {:ok, p} =
      Prospects.apply_scores(t, p, %{fit_score: 80, fit_band: "priority", warmth_score: 55})

    {:ok, _} = Prospects.update_lifecycle(t, p, %{connected: true})
    {:ok, _} = Workflows.ensure_state(t, p)

    step(t, p.id)
    step(t, p.id)
    assert step(t, p.id) == "wait_warmth"
    # Eligible → advance to outreach.
    assert step(t, p.id) == "outreach"
    # Outreach stage drafts a message and PAUSES for human approval.
    assert step(t, p.id) == "outreach"
    state = Workflows.get_state(t, p.id)
    assert state.paused
    assert state.pending_draft_id

    # Approving the message draft is the only thing that resumes the workflow.
    draft = Outreach.get_draft!(t, state.pending_draft_id)
    {:ok, approved} = Outreach.approve_draft(t, draft.id, %{"body" => draft.body}, u.id)
    :ok = Workflows.resume_after_approval(t, p.id, approved)

    resumed = Workflows.get_state(t, p.id)
    refute resumed.paused
    assert resumed.stage == "outreach_send"
  end
end
