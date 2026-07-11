defmodule Nerve.WorkflowsTest do
  @moduledoc """
  The OTP workflow engine (.docs/02, .docs/04 §3): strict sequence, never skip a cold
  profile, pause at the message-approval gate, resume only on human approval.
  """
  use Nerve.DataCase, async: false

  alias Nerve.{Workflows, Prospects, Outreach, Events, Scheduler, Tenancy}
  alias Nerve.BrowserOps.ActionAttempt
  alias Nerve.Workflows.State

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

  defp workflow_jobs(prospect_id) do
    [worker: Nerve.Workflows.ActionWorker, args: %{prospect_id: prospect_id}]
    |> Oban.Job.query()
    |> Repo.all()
  end

  defp clear_workflow_jobs(prospect_id) do
    query =
      [worker: Nerve.Workflows.ActionWorker, args: %{prospect_id: prospect_id}]
      |> Oban.Job.query()

    {:ok, _count} = Oban.delete_all_jobs(query)
    :ok
  end

  defp put_stage(tenant, prospect, attrs) do
    {:ok, state} = Workflows.ensure_state(tenant, prospect)

    Tenancy.with_tenant(tenant, fn ->
      state
      |> State.changeset(Enum.into(attrs, %{}))
      |> Repo.update!()
    end)
  end

  defp run_current_stage(tenant, prospect) do
    state = Workflows.get_state(tenant, prospect.id)
    prospect = Prospects.get!(tenant, prospect.id)
    Workflows.run_step(tenant, prospect, state)
  end

  defp assert_single_future_job(prospect_id) do
    [job] = workflow_jobs(prospect_id)
    assert job.state in ["scheduled", "available"]
    assert job.args["prospect_id"] == prospect_id
    job
  end

  defp action_attempts(tenant, prospect) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from a in ActionAttempt,
          where: a.prospect_id == ^prospect.id,
          order_by: [asc: a.inserted_at]
      )
    end)
  end

  test "advances strictly follow → like → connect → wait_warmth", %{tenant: t, prospect: p} do
    {:ok, state} = Workflows.ensure_state(t, p)
    assert state.stage == "follow"
    assert step(t, p.id) == "like"
    assert step(t, p.id) == "connect"
    assert step(t, p.id) == "wait_warmth"
  end

  test "browser workflow actions send exact action-specific params", %{
    tenant: t,
    user: u,
    prospect: p
  } do
    parent = self()
    post_url = p.engagement_post_url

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

    put_stage(t, p, stage: "follow", next_action_at: nil)
    clear_workflow_jobs(p.id)
    assert :ok = run_current_stage(t, p)

    assert_receive {:browser_execute,
                    %{
                      "action" => "follow",
                      "params" => %{"profile_url" => profile_url} = params
                    }}

    assert params == %{"profile_url" => profile_url}

    put_stage(t, p, stage: "like", next_action_at: nil)
    clear_workflow_jobs(p.id)
    assert :ok = run_current_stage(t, p)

    assert_receive {:browser_execute,
                    %{
                      "action" => "like",
                      "params" =>
                        %{"profile_url" => profile_url, "post_url" => ^post_url} = params
                    }}

    assert params == %{"profile_url" => profile_url, "post_url" => post_url}

    put_stage(t, p, stage: "connect", next_action_at: nil)
    clear_workflow_jobs(p.id)
    assert :ok = run_current_stage(t, p)

    assert_receive {:browser_execute,
                    %{
                      "action" => "connection_request",
                      "params" => %{"profile_url" => profile_url} = params
                    }}

    assert params == %{"profile_url" => profile_url}

    {:ok, draft} = Outreach.create_draft(t, p, "message", "Hi Jane - approved.", %{})
    {:ok, approved} = Outreach.approve_draft(t, draft.id, %{"body" => draft.body}, u.id)

    put_stage(t, p,
      stage: "outreach_send",
      pending_draft_id: approved.id,
      next_action_at: nil,
      paused: false
    )

    clear_workflow_jobs(p.id)
    assert :ok = run_current_stage(t, p)

    assert_receive {:browser_execute,
                    %{
                      "action" => "message",
                      "params" =>
                        %{
                          "profile_url" => profile_url,
                          "message_body" => "Hi Jane - approved."
                        } = params
                    }}

    assert params == %{"profile_url" => profile_url, "message_body" => "Hi Jane - approved."}
  end

  test "like stage skips safely when discovery has no provenance-backed post", %{tenant: t} do
    parent = self()
    prospect = prospect_fixture(t, engagement_post_url: nil, engagement_post_source: nil)

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(parent, {:browser_execute, Jason.decode!(body)})
      Req.Test.json(conn, %{"ok" => true, "session_health" => "ok", "result" => %{}})
    end)

    put_stage(t, prospect, stage: "like", next_action_at: nil)
    clear_workflow_jobs(prospect.id)

    assert {:cancel, "no provenance-backed post for like - skipped"} =
             run_current_stage(t, prospect)

    assert Workflows.get_state(t, prospect.id).stage == "connect"
    assert_single_future_job(prospect.id)
    refute_receive {:browser_execute, _}
  end

  test "ambiguous mutating action outcome pauses instead of retrying", %{tenant: t, prospect: p} do
    parent = self()

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(parent, {:browser_execute, Jason.decode!(body)})

      conn
      |> Plug.Conn.put_status(502)
      |> Req.Test.json(%{
        "ok" => false,
        "session_health" => "ok",
        "failed" => true,
        "outcome" => "outcome_unknown",
        "error" => "transport dropped after click",
        "events" => []
      })
    end)

    put_stage(t, p, stage: "connect", next_action_at: nil, paused: false)
    clear_workflow_jobs(p.id)

    assert {:cancel, "action outcome unknown - paused for reconciliation"} =
             run_current_stage(t, p)

    assert_receive {:browser_execute,
                    %{
                      "action" => "connection_request",
                      "idempotency_key" => idempotency_key,
                      "params" => %{"profile_url" => _profile_url}
                    }}

    assert is_binary(idempotency_key)

    [attempt] = action_attempts(t, p)
    assert attempt.id == idempotency_key
    assert attempt.action == "connection_request"
    assert attempt.status == "outcome_unknown"
    assert attempt.error == "transport dropped after click"

    paused = Workflows.get_state(t, p.id)
    assert paused.paused
    assert paused.paused_reason == "action_outcome_unknown"

    assert {:cancel, "workflow paused"} = Workflows.run_step(t, Prospects.get!(t, p.id), paused)
    refute_receive {:browser_execute, _}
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

  test "successor scheduling leaves exactly one future tick for runnable stages", %{
    tenant: t,
    prospect: p
  } do
    for stage <- ["follow", "like", "connect", "wait_warmth"] do
      put_stage(t, p, stage: stage, next_action_at: nil, paused: false)
      clear_workflow_jobs(p.id)

      assert :ok = run_current_stage(t, p)
      assert_single_future_job(p.id)
    end
  end

  test "cap deferral leaves exactly one future tick", %{tenant: t, prospect: p} do
    put_stage(t, p, stage: "follow", next_action_at: nil, paused: false)
    clear_workflow_jobs(p.id)

    for _ <- 1..30, do: Scheduler.reserve(t.id, :like)

    assert {:cancel, reason} = run_current_stage(t, p)
    assert reason =~ "daily_cap"
    assert_single_future_job(p.id)
  end

  test "start_from_queue refuses low-Fit prospects", %{tenant: t, prospect: p} do
    {:ok, p} =
      Prospects.apply_scores(t, p, %{fit_score: 30, fit_band: "discard", warmth_score: 80})

    assert {:error, :not_startable} = Workflows.start_from_queue(t, p)
    assert Workflows.get_state(t, p.id) == nil
  end

  test "start_from_queue refuses when the daily LinkedIn quota is exhausted", %{
    tenant: t,
    prospect: p
  } do
    {:ok, p} =
      Prospects.apply_scores(t, p, %{fit_score: 80, fit_band: "priority", warmth_score: 10})

    for _ <- 1..30, do: Scheduler.reserve(t.id, :like)

    assert {:error, :daily_cap} = Workflows.start_from_queue(t, p)
    assert Workflows.get_state(t, p.id) == nil
    assert workflow_jobs(p.id) == []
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

  test "resume_from_queue keeps a paused workflow paused when daily quota is exhausted", %{
    tenant: t,
    prospect: p
  } do
    {:ok, p} =
      Prospects.apply_scores(t, p, %{fit_score: 80, fit_band: "priority", warmth_score: 10})

    {:ok, _state} = Workflows.start_from_queue(t, p)
    {:ok, paused} = Workflows.pause_from_queue(t, p)
    assert paused.paused

    for _ <- 1..30, do: Scheduler.reserve(t.id, :like)

    assert {:error, :daily_cap} = Workflows.resume_from_queue(t, p)

    still_paused = Workflows.get_state(t, p.id)
    assert still_paused.paused
    assert still_paused.paused_reason == "operator_pause"
  end

  test "resume replaces a stale future workflow tick with an immediate job", %{
    tenant: t,
    prospect: p
  } do
    {:ok, _state} = Workflows.ensure_state(t, p)
    {:ok, future_job} = Workflows.enqueue_next(t.id, p.id, 4 * 86_400)

    assert {:ok, paused} = Workflows.pause_from_queue(t, p)
    assert paused.paused

    assert {:ok, resumed} = Workflows.resume_from_queue(t, p)
    refute resumed.paused

    [job] = workflow_jobs(p.id)
    refute job.id == future_job.id
    assert abs(DateTime.diff(job.scheduled_at, DateTime.utc_now(), :second)) <= 2
  end

  test "resume rolls back workflow state when audit fails", %{tenant: t, prospect: p} do
    {:ok, _state} = Workflows.ensure_state(t, p)
    {:ok, paused} = Workflows.pause_from_queue(t, p)
    assert paused.paused

    stub_pii_gate_reject("blocked")

    assert {:error, {:pii_gate_reject, _reason}} = Workflows.resume_from_queue(t, p)

    state = Workflows.get_state(t, p.id)
    assert state.paused
    assert state.paused_reason == "operator_pause"
    assert workflow_jobs(p.id) == []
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

    assert paused_event = workflow_event(p, "workflow_paused")
    assert paused_event.payload["source"] == "workflow_engine"
    assert paused_event.payload["stage"] == "outreach"
    assert paused_event.payload["workflow_status"] == "paused"
    assert paused_event.payload["pause_reason"] == "awaiting_message_approval"

    # Approving the message draft is the only thing that resumes the workflow.
    draft = Outreach.get_draft!(t, state.pending_draft_id)
    {:ok, approved} = Outreach.approve_draft(t, draft.id, %{"body" => draft.body}, u.id)
    :ok = Workflows.resume_after_approval(t, p.id, approved)

    resumed = Workflows.get_state(t, p.id)
    refute resumed.paused
    assert resumed.stage == "outreach_send"

    assert resumed_event = workflow_event(p, "workflow_resumed")
    assert resumed_event.payload["source"] == "approval_queue"
    assert resumed_event.payload["stage"] == "outreach_send"
    assert resumed_event.payload["workflow_status"] == "running"
    assert resumed_event.payload["pause_reason"] == "awaiting_message_approval"
  end

  test "a paused workflow tick is ignored and does not create duplicate message drafts", %{
    tenant: t,
    prospect: p
  } do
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
    assert length(Outreach.list_pending(t)) == 1

    assert {:cancel, "workflow paused"} =
             Workflows.run_step(t, Prospects.get!(t, p.id), paused)

    assert length(Outreach.list_pending(t)) == 1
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

    assert sent_event = workflow_event(p, "message_sent")
    assert sent_event.payload["direction"] == "outbound"
  end
end
