defmodule Nerve.WorkflowsTest do
  @moduledoc """
  The OTP workflow engine (.docs/02, .docs/04 §3): strict sequence, never skip a cold
  profile, pause at the message-approval gate, resume only on human approval, and
  cancel pending automation the instant an inbound reply lands.
  """
  use Nerve.DataCase, async: false

  alias Nerve.{Events, LinkedIn, Outreach, Prospects, Suppressions, Workflows}
  alias Nerve.Workflows.ActionWorker

  setup do
    stub_browser_ok()
    tenant = tenant_fixture()
    prospect = prospect_fixture(tenant)
    intelligence_fixture(tenant, prospect)

    %{
      tenant: tenant,
      user: user_fixture(tenant),
      campaign: active_campaign_fixture(tenant),
      prospect: prospect
    }
  end

  # The worker pool now answers with the outcome-tagged contract the new BrowserOps
  # resolves on (succeeded / failed_safe / outcome_unknown), not the old {ok:true}.
  defp stub_browser_ok do
    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)

      Req.Test.json(conn, %{
        "outcome" => "succeeded",
        "external_evidence" => %{
          "verified" => true,
          "egress_ip" => request["expected_egress_ip"],
          "egress_timezone" => request["timezone_id"],
          "proxy_fingerprint" => request["expected_proxy_fingerprint"],
          "connection_version" => request["connection_version"]
        },
        "storage_state" => %{"cookies" => [], "origins" => []}
      })
    end)
  end

  # Fit-qualifies a prospect so the workflow is startable (startable/2 gates on Fit).
  defp qualify_fit(tenant, prospect) do
    {:ok, prospect} =
      Prospects.apply_scores(tenant, prospect, %{fit_score: 80, fit_band: "priority"})

    prospect
  end

  # Runs the current stage with fresh state + prospect, returns the new stage.
  defp step(tenant, prospect_id) do
    state = Workflows.get_state(tenant, prospect_id)
    prospect = Prospects.get!(tenant, prospect_id)
    :ok = Workflows.run_step(tenant, prospect, state)
    Workflows.get_state(tenant, prospect_id).stage
  end

  defp reach_approved_message(tenant, user, campaign, prospect) do
    {:ok, prospect} =
      Prospects.apply_scores(tenant, prospect, %{
        fit_score: 80,
        fit_band: "priority",
        warmth_score: 55
      })

    {:ok, _} = Prospects.update_lifecycle(tenant, prospect, %{connected: true})
    {:ok, _} = Workflows.start_campaign_prospect(tenant, campaign, prospect)
    advance_to_wait_warmth(tenant, user, prospect.id)

    :ok =
      Workflows.run_step(
        tenant,
        Prospects.get!(tenant, prospect.id),
        Workflows.get_state(tenant, prospect.id)
      )

    state = Workflows.get_state(tenant, prospect.id)
    draft = Outreach.get_draft!(tenant, state.pending_draft_id)

    case Registry.lookup(Nerve.Workflows.Registry, prospect.id) do
      [{pid, _}] -> GenServer.stop(pid, :normal)
      [] -> :ok
    end

    {:ok, approved} = Outreach.approve_draft(tenant, draft.id, %{"body" => draft.body}, user.id)
    {prospect, approved}
  end

  defp advance_to_wait_warmth(tenant, user, prospect_id) do
    assert step(tenant, prospect_id) == "like"
    assert step(tenant, prospect_id) == "comment"

    :ok =
      Workflows.run_step(
        tenant,
        Prospects.get!(tenant, prospect_id),
        Workflows.get_state(tenant, prospect_id)
      )

    comment_state = Workflows.get_state(tenant, prospect_id)
    assert comment_state.paused_reason == "awaiting_content_approval"
    draft = Outreach.get_draft!(tenant, comment_state.pending_draft_id)

    case Registry.lookup(Nerve.Workflows.Registry, prospect_id) do
      [{pid, _}] -> GenServer.stop(pid, :normal)
      [] -> :ok
    end

    {:ok, approved} = Outreach.approve_draft(tenant, draft.id, %{}, user.id)
    :ok = Workflows.resume_after_approval(tenant, prospect_id, approved)

    assert step(tenant, prospect_id) == "connect"
    assert step(tenant, prospect_id) == "wait_warmth"
  end

  test "advances strictly follow → like → comment → connect → wait_warmth", %{
    tenant: t,
    user: u,
    campaign: c,
    prospect: p
  } do
    p = qualify_fit(t, p)
    {:ok, state} = Workflows.start_campaign_prospect(t, c, p)
    assert state.stage == "follow"
    advance_to_wait_warmth(t, u, p.id)
  end

  test "never skips a cold profile ahead to outreach", %{
    tenant: t,
    user: u,
    campaign: c,
    prospect: p
  } do
    p = qualify_fit(t, p)
    {:ok, _} = Workflows.start_campaign_prospect(t, c, p)
    advance_to_wait_warmth(t, u, p.id)
    assert Workflows.get_state(t, p.id).stage == "wait_warmth"
    # Cold on Warmth → parks at wait_warmth, never advances to outreach on Fit alone.
    assert step(t, p.id) == "wait_warmth"
  end

  test "an eligible prospect reaches outreach, pauses, and resumes only on approval", %{
    tenant: t,
    user: u,
    campaign: c,
    prospect: p
  } do
    {:ok, p} =
      Prospects.apply_scores(t, p, %{fit_score: 80, fit_band: "priority", warmth_score: 55})

    {:ok, _} = Prospects.update_lifecycle(t, p, %{connected: true})
    {:ok, _} = Workflows.start_campaign_prospect(t, c, p)

    advance_to_wait_warmth(t, u, p.id)
    assert Workflows.get_state(t, p.id).stage == "wait_warmth"

    # Eligible → drafts a message and PAUSES for human approval (no auto-send under
    # the review_required policy).
    :ok = Workflows.run_step(t, Prospects.get!(t, p.id), Workflows.get_state(t, p.id))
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

  test "approval does not resume automation after an inbound reply", %{
    tenant: t,
    user: u,
    campaign: c,
    prospect: p
  } do
    {:ok, p} =
      Prospects.apply_scores(t, p, %{fit_score: 80, fit_band: "priority", warmth_score: 55})

    {:ok, _} = Prospects.update_lifecycle(t, p, %{connected: true})
    {:ok, _} = Workflows.start_campaign_prospect(t, c, p)

    advance_to_wait_warmth(t, u, p.id)
    :ok = Workflows.run_step(t, Prospects.get!(t, p.id), Workflows.get_state(t, p.id))

    state = Workflows.get_state(t, p.id)
    draft = Outreach.get_draft!(t, state.pending_draft_id)

    :ok = Workflows.halt_for_reply(t, p.id)
    {:ok, approved} = Outreach.approve_draft(t, draft.id, %{"body" => draft.body}, u.id)

    assert :ignore = Workflows.resume_after_approval(t, p.id, approved)

    halted = Workflows.get_state(t, p.id)
    assert halted.paused
    assert halted.paused_reason == "inbound_reply"
    assert halted.stage == "wait_warmth"
    assert all_enqueued(worker: ActionWorker) == []
  end

  test "approval resume rolls back state and job deletion when insertion fails", %{
    tenant: tenant,
    user: user,
    campaign: campaign,
    prospect: prospect
  } do
    {_prospect, approved} = reach_approved_message(tenant, user, campaign, prospect)

    {:ok, _stale_job} =
      %{tenant_id: tenant.id, prospect_id: prospect.id}
      |> ActionWorker.new(
        unique: false,
        scheduled_at: DateTime.add(DateTime.utc_now(), 86_400, :second)
      )
      |> Oban.insert()

    [existing_job] = all_enqueued(worker: ActionWorker)

    assert {:error, {:approval_resume_failed, :forced_insert_failure}} =
             Workflows.resume_after_approval(tenant, prospect.id, approved,
               insert_job: fn _changeset -> {:error, :forced_insert_failure} end
             )

    state = Workflows.get_state(tenant, prospect.id)
    assert state.paused
    assert state.paused_reason == "awaiting_message_approval"
    assert [%{id: job_id}] = all_enqueued(worker: ActionWorker)
    assert job_id == existing_job.id
  end

  test "already resumed approval repairs missing jobs and removes duplicates", %{
    tenant: tenant,
    user: user,
    campaign: campaign,
    prospect: prospect
  } do
    {_prospect, approved} = reach_approved_message(tenant, user, campaign, prospect)
    :ok = Workflows.resume_after_approval(tenant, prospect.id, approved)

    {:ok, _} =
      Oban.delete_all_jobs(
        Oban.Job.query(worker: ActionWorker, args: %{prospect_id: prospect.id})
      )

    assert all_enqueued(worker: ActionWorker) == []
    assert :ok = Workflows.resume_after_approval(tenant, prospect.id, approved)
    assert [_job] = all_enqueued(worker: ActionWorker)

    {:ok, _} =
      %{tenant_id: tenant.id, prospect_id: prospect.id}
      |> ActionWorker.new(unique: false, scheduled_at: DateTime.utc_now())
      |> Oban.insert()

    assert length(all_enqueued(worker: ActionWorker)) == 2
    assert :ok = Workflows.resume_after_approval(tenant, prospect.id, approved)
    assert [_job] = all_enqueued(worker: ActionWorker)
  end

  test "concurrent duplicate approvals leave exactly one next-action job", %{
    tenant: tenant,
    user: user,
    campaign: campaign,
    prospect: prospect
  } do
    {_prospect, approved} = reach_approved_message(tenant, user, campaign, prospect)

    results =
      1..2
      |> Task.async_stream(
        fn _ -> Workflows.resume_after_approval(tenant, prospect.id, approved) end,
        ordered: false,
        timeout: 10_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert results == [:ok, :ok]
    assert [_job] = all_enqueued(worker: ActionWorker)
  end

  test "message reauth pauses the workflow", ctx do
    {_prospect, approved} =
      reach_approved_message(ctx.tenant, ctx.user, ctx.campaign, ctx.prospect)

    :ok = Workflows.resume_after_approval(ctx.tenant, ctx.prospect.id, approved)

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      Req.Test.json(conn, %{
        "outcome" => "failed_safe",
        "session_health" => "expired",
        "reauth_required" => true,
        "external_evidence" => %{}
      })
    end)

    assert {:cancel, "LinkedIn session requires reauthentication"} =
             Workflows.run_step(
               ctx.tenant,
               Prospects.get!(ctx.tenant, ctx.prospect.id),
               Workflows.get_state(ctx.tenant, ctx.prospect.id)
             )

    state = Workflows.get_state(ctx.tenant, ctx.prospect.id)
    assert state.paused
    assert state.paused_reason == "session_reauth_required"
  end

  test "message failed-safe advances generation so a retry uses a new attempt", ctx do
    {_prospect, approved} =
      reach_approved_message(ctx.tenant, ctx.user, ctx.campaign, ctx.prospect)

    :ok = Workflows.resume_after_approval(ctx.tenant, ctx.prospect.id, approved)
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      call = Agent.get_and_update(calls, &{&1, &1 + 1})

      if call == 0 do
        Req.Test.json(conn, %{
          "outcome" => "failed_safe",
          "session_health" => "ok",
          "error" => "browser_start_failed",
          "external_evidence" => %{}
        })
      else
        Req.Test.json(conn, %{
          "outcome" => "succeeded",
          "external_evidence" => %{},
          "storage_state" => %{"cookies" => [], "origins" => []}
        })
      end
    end)

    before = Workflows.get_state(ctx.tenant, ctx.prospect.id)

    assert {:error, :safe_dispatch_failure} =
             Workflows.run_step(
               ctx.tenant,
               Prospects.get!(ctx.tenant, ctx.prospect.id),
               before
             )

    retry_state = Workflows.get_state(ctx.tenant, ctx.prospect.id)
    assert retry_state.action_generation == before.action_generation + 1
    assert retry_state.attempts == before.attempts + 1

    assert :ok =
             Workflows.run_step(
               ctx.tenant,
               Prospects.get!(ctx.tenant, ctx.prospect.id),
               retry_state
             )

    assert Workflows.get_state(ctx.tenant, ctx.prospect.id).stage == "followup_wait"
  end

  test "external message success is authoritative and repairs every rolled-back local effect",
       ctx do
    {_prospect, approved} =
      reach_approved_message(ctx.tenant, ctx.user, ctx.campaign, ctx.prospect)

    :ok = Workflows.resume_after_approval(ctx.tenant, ctx.prospect.id, approved)
    state = Workflows.get_state(ctx.tenant, ctx.prospect.id)

    assert {:error, {:workflow_transition_failed, :forced_after_external_success}} =
             Workflows.run_step(
               ctx.tenant,
               Prospects.get!(ctx.tenant, ctx.prospect.id),
               state,
               local_transition_hook: fn :before_workflow_update ->
                 {:error, :forced_after_external_success}
               end
             )

    rolled_back_state = Workflows.get_state(ctx.tenant, ctx.prospect.id)
    assert rolled_back_state.stage == "outreach_send"
    assert Outreach.get_draft!(ctx.tenant, approved.id).status == "approved"

    assert :ok =
             Workflows.run_step(
               ctx.tenant,
               Prospects.get!(ctx.tenant, ctx.prospect.id),
               rolled_back_state
             )

    repaired = Workflows.get_state(ctx.tenant, ctx.prospect.id)
    assert repaired.stage == "followup_wait"
    assert repaired.followup_delay_days in 3..5
    assert repaired.followup_scheduled_at
    assert repaired.next_action_at

    assert abs(DateTime.diff(repaired.followup_scheduled_at, repaired.next_action_at, :second)) <=
             1

    assert Outreach.get_draft!(ctx.tenant, approved.id).status == "dispatched"
    assert length(all_enqueued(worker: ActionWorker)) == 1
  end

  test "message dispatch pauses when its LinkedIn account is unavailable", ctx do
    {_prospect, approved} =
      reach_approved_message(ctx.tenant, ctx.user, ctx.campaign, ctx.prospect)

    :ok = Workflows.resume_after_approval(ctx.tenant, ctx.prospect.id, approved)
    account = LinkedIn.get_account!(ctx.tenant, ctx.campaign.linkedin_account_id)
    {:ok, _} = LinkedIn.pause_account(ctx.tenant, account, "test_pause")

    assert {:cancel, "LinkedIn account unavailable"} =
             Workflows.run_step(
               ctx.tenant,
               Prospects.get!(ctx.tenant, ctx.prospect.id),
               Workflows.get_state(ctx.tenant, ctx.prospect.id)
             )

    state = Workflows.get_state(ctx.tenant, ctx.prospect.id)
    assert state.paused
    assert state.paused_reason == "linkedin_account_unavailable"
  end

  test "an inbound reply halts pending automation and cancels the scheduled action", %{
    tenant: t,
    campaign: c,
    prospect: p
  } do
    p = qualify_fit(t, p)
    {:ok, _} = Workflows.start_campaign_prospect(t, c, p)

    # Starting a prospect schedules exactly one future action job.
    assert [_job] = all_enqueued(worker: ActionWorker)

    :ok = Workflows.halt_for_reply(t, p.id)

    state = Workflows.get_state(t, p.id)
    assert state.paused
    assert state.paused_reason == "inbound_reply"
    # The core invariant: a reply cancels pending automation — no job remains.
    assert all_enqueued(worker: ActionWorker) == []
  end

  test "automatic follow-ups stop exactly at the campaign maximum", ctx do
    account = LinkedIn.get_account!(ctx.tenant, ctx.campaign.linkedin_account_id)

    campaign =
      active_campaign_fixture(ctx.tenant, %{
        linkedin_account: account,
        automation_policy: "automatic",
        max_followups: 2,
        followup_interval_days: 3
      })

    {:ok, prospect} =
      Prospects.apply_scores(ctx.tenant, ctx.prospect, %{
        fit_score: 80,
        fit_band: "priority",
        warmth_score: 55
      })

    {:ok, prospect} = Prospects.update_lifecycle(ctx.tenant, prospect, %{connected: true})
    {:ok, _state} = Workflows.start_campaign_prospect(ctx.tenant, campaign, prospect)

    Enum.each(1..4, fn _ -> step(ctx.tenant, prospect.id) end)
    assert step(ctx.tenant, prospect.id) == "followup_wait"
    initial_wait = Workflows.get_state(ctx.tenant, prospect.id)
    assert initial_wait.followup_count == 0
    assert initial_wait.followup_delay_days in 3..5
    assert initial_wait.followup_scheduled_at

    assert step(ctx.tenant, prospect.id) == "followup_wait"
    first_followup = Workflows.get_state(ctx.tenant, prospect.id)
    assert first_followup.followup_count == 1
    assert first_followup.followup_delay_days in 3..5

    assert DateTime.compare(
             first_followup.followup_scheduled_at,
             initial_wait.followup_scheduled_at
           ) in [
             :gt,
             :eq
           ]

    assert step(ctx.tenant, prospect.id) == "done"
    assert Workflows.get_state(ctx.tenant, prospect.id).followup_count == 2

    followups =
      prospect.prospect_ref
      |> Events.history(limit: 100)
      |> Enum.count(&(&1.event_type == "followup_sent"))

    assert followups == 2

    assert :ok =
             Workflows.run_step(
               ctx.tenant,
               Prospects.get!(ctx.tenant, prospect.id),
               Workflows.get_state(ctx.tenant, prospect.id)
             )

    assert Workflows.get_state(ctx.tenant, prospect.id).followup_count == 2
  end

  test "permanent suppression cannot be bypassed by resume or re-enrollment", ctx do
    prospect = qualify_fit(ctx.tenant, ctx.prospect)
    {:ok, _state} = Workflows.start_campaign_prospect(ctx.tenant, ctx.campaign, prospect)

    assert {:ok, _suppression} =
             Suppressions.suppress(ctx.tenant, prospect.id, %{
               reason: "opt_out",
               matched_phrase: "stop"
             })

    assert :ok = Workflows.halt_for_suppression(ctx.tenant, prospect.id)

    assert {:error, :prospect_suppressed} =
             Workflows.resume_after_handoff(ctx.tenant, prospect.id)

    assert {:error, :prospect_suppressed} =
             Workflows.start_campaign_prospect(ctx.tenant, ctx.campaign, prospect)

    state = Workflows.get_state(ctx.tenant, prospect.id)
    assert state.stage == "frozen"
    assert state.paused_reason == "prospect_suppressed"
    assert all_enqueued(worker: ActionWorker) == []
  end

  test "an invalid browser response pauses the account and requires reconciliation", %{
    tenant: tenant,
    campaign: campaign,
    prospect: prospect
  } do
    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      Req.Test.json(conn, %{"unexpected" => "response"})
    end)

    prospect = qualify_fit(tenant, prospect)
    {:ok, _state} = Workflows.start_campaign_prospect(tenant, campaign, prospect)

    assert {:cancel, "action outcome requires reconciliation"} =
             Workflows.run_step(
               tenant,
               Prospects.get!(tenant, prospect.id),
               Workflows.get_state(tenant, prospect.id)
             )

    state = Workflows.get_state(tenant, prospect.id)
    account = LinkedIn.get_account!(tenant, campaign.linkedin_account_id)

    assert state.paused
    assert state.paused_reason == "action_outcome_unknown"
    assert account.status == "paused"
    assert account.pause_reason == "invalid_worker_response"
  end

  test "normal state advance and replacement job roll back together and recover once", %{
    tenant: tenant,
    campaign: campaign,
    prospect: prospect
  } do
    prospect = qualify_fit(tenant, prospect)
    {:ok, state} = Workflows.start_campaign_prospect(tenant, campaign, prospect)
    assert [_job] = all_enqueued(worker: ActionWorker)

    assert {:error, {:workflow_transition_failed, :injected_insert_failure}} =
             Workflows.transition_and_schedule(tenant, state, %{stage: "like"}, 60,
               insert_job: fn _changeset -> {:error, :injected_insert_failure} end
             )

    unchanged = Workflows.get_state(tenant, prospect.id)
    assert unchanged.stage == "follow"
    assert unchanged.lock_version == state.lock_version
    assert [_job] = all_enqueued(worker: ActionWorker)

    assert {:ok, advanced} =
             Workflows.transition_and_schedule(tenant, unchanged, %{stage: "like"}, 60)

    assert advanced.stage == "like"
    assert advanced.next_action_at
    assert [_job] = all_enqueued(worker: ActionWorker)
  end

  test "a rotated proxy egress pauses the workflow before its action", %{
    tenant: tenant,
    campaign: campaign,
    prospect: prospect
  } do
    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      conn
      |> Plug.Conn.put_status(502)
      |> Req.Test.json(%{
        "outcome" => "failed_safe",
        "session_health" => "ok",
        "error" => "proxy_egress_mismatch",
        "external_evidence" => %{"mutation_attempted" => false}
      })
    end)

    prospect = qualify_fit(tenant, prospect)
    {:ok, _state} = Workflows.start_campaign_prospect(tenant, campaign, prospect)

    assert {:cancel, "LinkedIn proxy verification failed"} =
             Workflows.run_step(
               tenant,
               Prospects.get!(tenant, prospect.id),
               Workflows.get_state(tenant, prospect.id)
             )

    state = Workflows.get_state(tenant, prospect.id)
    assert state.paused
    assert state.paused_reason == "proxy_egress_mismatch"
    assert all_enqueued(worker: ActionWorker) == []
  end
end
