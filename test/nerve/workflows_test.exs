defmodule Nerve.WorkflowsTest do
  @moduledoc """
  The OTP workflow engine (.docs/02, .docs/04 §3): strict sequence, never skip a cold
  profile, pause at the message-approval gate, resume only on human approval, and
  cancel pending automation the instant an inbound reply lands.
  """
  use Nerve.DataCase, async: false

  alias Nerve.{LinkedIn, Outreach, Prospects, Workflows}
  alias Nerve.Workflows.ActionWorker

  setup do
    stub_browser_ok()
    tenant = tenant_fixture()

    %{
      tenant: tenant,
      user: user_fixture(tenant),
      campaign: active_campaign_fixture(tenant),
      prospect: prospect_fixture(tenant)
    }
  end

  # The worker pool now answers with the outcome-tagged contract the new BrowserOps
  # resolves on (succeeded / failed_safe / outcome_unknown), not the old {ok:true}.
  defp stub_browser_ok do
    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      Req.Test.json(conn, %{
        "outcome" => "succeeded",
        "external_evidence" => %{"verified" => true}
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

  test "advances strictly follow → like → comment → connect → wait_warmth", %{
    tenant: t,
    campaign: c,
    prospect: p
  } do
    p = qualify_fit(t, p)
    {:ok, state} = Workflows.start_campaign_prospect(t, c, p)
    assert state.stage == "follow"
    assert step(t, p.id) == "like"
    assert step(t, p.id) == "comment"
    assert step(t, p.id) == "connect"
    assert step(t, p.id) == "wait_warmth"
  end

  test "never skips a cold profile ahead to outreach", %{tenant: t, campaign: c, prospect: p} do
    p = qualify_fit(t, p)
    {:ok, _} = Workflows.start_campaign_prospect(t, c, p)
    Enum.each(1..4, fn _ -> step(t, p.id) end)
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

    Enum.each(1..4, fn _ -> step(t, p.id) end)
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

    Enum.each(1..4, fn _ -> step(t, p.id) end)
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
end
