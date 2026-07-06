defmodule Nerve.WorkflowsTest do
  @moduledoc """
  The OTP workflow engine (.docs/02, .docs/04 §3): strict sequence, never skip a cold
  profile, pause at the message-approval gate, resume only on human approval.
  """
  use Nerve.DataCase, async: false

  alias Nerve.{Workflows, Prospects, Outreach, Events}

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

  defp workflow_event(prospect, event_type) do
    prospect.prospect_ref
    |> Events.history(limit: 20)
    |> Enum.find(&(&1.event_type == event_type))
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

  test "start_from_queue starts a startable prospect and schedules the first tick", %{
    tenant: t,
    prospect: p
  } do
    {:ok, p} =
      Prospects.apply_scores(t, p, %{fit_score: 80, fit_band: "priority", warmth_score: 10})

    assert {:ok, state} = Workflows.start_from_queue(t, p)
    assert state.stage == "follow"

    assert_enqueued(
      worker: Nerve.Workflows.ActionWorker,
      args: %{tenant_id: t.id, prospect_id: p.id}
    )

    assert Workflows.workflow_summary(t, p.id).status == :running

    assert Events.count_since(t, "workflow_started", ~U[2000-01-01 00:00:00Z]) == 1
    assert event = workflow_event(p, "workflow_started")
    assert event.payload["source"] == "operator_queue"
    assert event.payload["stage"] == "follow"
    assert event.payload["workflow_status"] == "running"
  end

  test "start_from_queue refuses low-Fit prospects", %{tenant: t, prospect: p} do
    {:ok, p} =
      Prospects.apply_scores(t, p, %{fit_score: 30, fit_band: "discard", warmth_score: 80})

    assert {:error, :not_startable} = Workflows.start_from_queue(t, p)
    assert Workflows.get_state(t, p.id) == nil
  end

  test "operator pause and resume keep a workflow controllable from the queue", %{
    tenant: t,
    prospect: p
  } do
    {:ok, p} =
      Prospects.apply_scores(t, p, %{fit_score: 80, fit_band: "priority", warmth_score: 10})

    {:ok, _state} = Workflows.start_from_queue(t, p)

    assert {:ok, paused} = Workflows.pause_from_queue(t, p)
    assert paused.paused
    assert paused.paused_reason == "operator_pause"
    assert Workflows.workflow_summary(t, p.id).can_resume

    assert {:ok, resumed} = Workflows.resume_from_queue(t, p)
    refute resumed.paused
    assert resumed.paused_reason == nil
    assert resumed.next_action_at
    assert Workflows.workflow_summary(t, p.id).status == :running

    assert Events.count_since(t, "workflow_paused", ~U[2000-01-01 00:00:00Z]) == 1
    assert Events.count_since(t, "workflow_resumed", ~U[2000-01-01 00:00:00Z]) == 1

    assert paused_event = workflow_event(p, "workflow_paused")
    assert paused_event.payload["stage"] == "follow"
    assert paused_event.payload["pause_reason"] == "operator_pause"

    assert resumed_event = workflow_event(p, "workflow_resumed")
    assert resumed_event.payload["workflow_status"] == "running"
    assert resumed_event.payload["pause_reason"] == "operator_pause"
  end

  test "freezing from the queue stops the workflow and freezes the prospect", %{
    tenant: t,
    prospect: p
  } do
    {:ok, p} =
      Prospects.apply_scores(t, p, %{fit_score: 80, fit_band: "priority", warmth_score: 10})

    {:ok, _state} = Workflows.start_from_queue(t, p)

    assert {:ok, frozen} = Workflows.freeze_from_queue(t, p)
    assert frozen.stage == "frozen"
    assert frozen.paused

    assert Prospects.get!(t, p.id).status == "frozen"
    assert Workflows.workflow_summary(t, p.id).status == :done
    assert Workflows.workflow_summary(t, p.id).label == "Frozen"

    assert Events.count_since(t, "workflow_frozen", ~U[2000-01-01 00:00:00Z]) == 1
    assert event = workflow_event(p, "workflow_frozen")
    assert event.payload["stage"] == "frozen"
    assert event.payload["workflow_status"] == "frozen"
    assert event.payload["pause_reason"] == "operator_freeze"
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
    refute Workflows.workflow_summary(t, p.id).can_resume
    assert {:error, :approval_required} = Workflows.resume_from_queue(t, p)

    # Approving the message draft is the only thing that resumes the workflow.
    draft = Outreach.get_draft!(t, state.pending_draft_id)
    {:ok, approved} = Outreach.approve_draft(t, draft.id, %{"body" => draft.body}, u.id)
    :ok = Workflows.resume_after_approval(t, p.id, approved)

    resumed = Workflows.get_state(t, p.id)
    refute resumed.paused
    assert resumed.stage == "outreach_send"
  end

  test "an approved message draft is dispatched, logged, and completes the workflow", %{
    tenant: t,
    user: u,
    prospect: p
  } do
    parent = self()

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(parent, {:browser_execute, Jason.decode!(body)})

      Req.Test.json(conn, %{
        "ok" => true,
        "session_health" => "ok",
        "result" => %{},
        "events" => []
      })
    end)

    {:ok, p} =
      Prospects.apply_scores(t, p, %{fit_score: 80, fit_band: "priority", warmth_score: 55})

    {:ok, _} = Prospects.update_lifecycle(t, p, %{connected: true})
    {:ok, _} = Workflows.ensure_state(t, p)

    step(t, p.id)
    step(t, p.id)
    step(t, p.id)
    step(t, p.id)
    step(t, p.id)

    paused = Workflows.get_state(t, p.id)
    assert paused.paused
    draft = Outreach.get_draft!(t, paused.pending_draft_id)
    approved_body = "Hi Jane - approved final message."

    {:ok, approved} = Outreach.approve_draft(t, draft.id, %{"body" => approved_body}, u.id)
    :ok = Workflows.resume_after_approval(t, p.id, approved)

    assert step(t, p.id) == "done"

    assert_receive {:browser_execute,
                    %{
                      "action" => "message",
                      "params" => %{
                        "profile_url" => _profile_url,
                        "message_body" => ^approved_body
                      }
                    }}

    dispatched = Outreach.get_draft!(t, draft.id)
    assert dispatched.status == "dispatched"
    assert Events.count_since(t, "message_sent", ~U[2000-01-01 00:00:00Z]) == 1
  end
end
