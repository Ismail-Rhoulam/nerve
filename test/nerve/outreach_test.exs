defmodule Nerve.OutreachTest do
  @moduledoc "The human approval gate + reply classification → SQL handoff (.docs/02, .docs/04)."
  use Nerve.DataCase, async: false

  alias Nerve.{Outreach, Prospects, Events, Workflows}

  @epoch ~U[2000-01-01 00:00:00Z]

  setup do
    tenant = tenant_fixture()
    user = user_fixture(tenant)
    prospect = prospect_fixture(tenant)
    %{tenant: tenant, user: user, prospect: prospect}
  end

  defp workflow_jobs(prospect_id) do
    [worker: Nerve.Workflows.ActionWorker, args: %{prospect_id: prospect_id}]
    |> Oban.Job.query()
    |> Repo.all()
  end

  test "a draft only reaches :approved through approve_draft", %{tenant: t, user: u, prospect: p} do
    {:ok, draft} = Outreach.create_draft(t, p, "message", "Hi there")
    assert draft.status == "pending"

    {:ok, approved} = Outreach.approve_draft(t, draft.id, %{"body" => "Hi there, edited"}, u.id)
    assert approved.status == "approved"
    assert approved.body == "Hi there, edited"
    assert approved.approved_by == u.id
  end

  test "approving an already-resolved draft is rejected by the state machine", %{
    tenant: t,
    user: u,
    prospect: p
  } do
    {:ok, draft} = Outreach.create_draft(t, p, "comment", "nice post")
    {:ok, _} = Outreach.approve_draft(t, draft.id, %{"body" => "nice post"}, u.id)

    assert {:error, %Ecto.Changeset{}} =
             Outreach.approve_draft(t, draft.id, %{"body" => "again"}, u.id)
  end

  test "reject moves a draft out of the queue", %{tenant: t, user: u, prospect: p} do
    {:ok, draft} = Outreach.create_draft(t, p, "comment", "draft")
    {:ok, rejected} = Outreach.reject_draft(t, draft.id, u.id)
    assert rejected.status == "rejected"
    assert Outreach.list_pending(t) == []
  end

  test "a pending draft can be saved without approving it", %{tenant: t, prospect: p} do
    {:ok, draft} = Outreach.create_draft(t, p, "message", "Original draft")

    assert {:ok, saved} =
             Outreach.update_draft_body(t, draft.id, %{"body" => "  Edited draft  "})

    assert saved.status == "pending"
    assert saved.body == "Edited draft"
    assert Outreach.get_draft!(t, draft.id).body == "Edited draft"
  end

  test "pending draft lookup returns the active review work for a prospect", %{
    tenant: t,
    user: u,
    prospect: p
  } do
    assert Outreach.pending_for_prospect(t, p) == nil

    {:ok, draft} = Outreach.create_draft(t, p, "message", "Needs review")

    assert Outreach.pending_for_prospect(t, p).id == draft.id
    assert Outreach.pending_for_prospects(t, [p.id])[p.id].id == draft.id

    {:ok, _approved} = Outreach.approve_draft(t, draft.id, %{"body" => "Approved"}, u.id)

    assert Outreach.pending_for_prospect(t, p) == nil
    assert Outreach.pending_for_prospects(t, [p.id]) == %{}
  end

  test "a resolved draft cannot be edited", %{tenant: t, user: u, prospect: p} do
    {:ok, draft} = Outreach.create_draft(t, p, "message", "Original draft")
    {:ok, _approved} = Outreach.approve_draft(t, draft.id, %{"body" => "Approved"}, u.id)

    assert {:error, %Ecto.Changeset{}} =
             Outreach.update_draft_body(t, draft.id, %{"body" => "Too late"})
  end

  test "rejecting an already-resolved draft is rejected by the state machine", %{
    tenant: t,
    user: u,
    prospect: p
  } do
    {:ok, draft} = Outreach.create_draft(t, p, "message", "draft")
    {:ok, _approved} = Outreach.approve_draft(t, draft.id, %{"body" => "approved"}, u.id)

    assert {:error, %Ecto.Changeset{}} = Outreach.reject_draft(t, draft.id, u.id)
  end

  test "approval is blocked for terminal prospects", %{tenant: t, user: u, prospect: p} do
    {:ok, terminal} = Prospects.update_lifecycle(t, p, %{status: "sql"})
    {:ok, draft} = Outreach.create_draft(t, terminal, "message", "Terminal draft")

    assert {:error, %Ecto.Changeset{}} =
             Outreach.approve_draft(t, draft.id, %{"body" => "Approved"}, u.id)

    assert Outreach.get_draft!(t, draft.id).status == "pending"
  end

  test "a buying-intent reply fires the SQL handoff and stops the thread", %{
    tenant: t,
    user: u,
    prospect: p
  } do
    {:ok, _state} = Workflows.ensure_state(t, p)
    {:ok, _job} = Workflows.enqueue_next(t.id, p.id, 4 * 86_400)
    assert [_job] = workflow_jobs(p.id)

    {:ok, :buying_intent} =
      Outreach.record_reply(t, p, nil, "What's your pricing? Can we book a demo next week?")

    assert Events.count_since(t, "sql_handoff", @epoch) == 1
    assert Prospects.get!(t, p.id).status == "sql"
    assert workflow_jobs(p.id) == []

    state = Workflows.get_state(t, p.id)
    assert state.stage == "sql"
    assert state.paused
    assert state.paused_reason == "sql_handoff"

    [handoff] = Outreach.list_open_handoffs(t)
    assert handoff.prospect_id == p.id
    assert handoff.assignee_id == u.id
    assert handoff.classification == "buying_intent"
    assert handoff.signal == "buying_intent_reply"
    assert handoff.reply_body == "What's your pricing? Can we book a demo next week?"

    [notification] = Outreach.list_notifications(t, u)
    assert notification.kind == "handoff_opened"
    assert notification.status == "unread"
    assert notification.handoff_case_id == handoff.id

    assert_enqueued(
      worker: Nerve.CRM.SyncWorker,
      args: %{tenant_id: t.id, prospect_id: p.id}
    )
  end

  test "a neutral reply is recorded without an SQL handoff", %{tenant: t, prospect: p} do
    {:ok, classification} = Outreach.record_reply(t, p, nil, "ok")
    assert classification in [:neutral, :positive]
    assert Events.count_since(t, "sql_handoff", @epoch) == 0
  end

  test "freeze resets warmth and pauses the prospect", %{tenant: t, prospect: p} do
    {:ok, frozen} = Outreach.freeze(t, p)
    assert frozen.status == "frozen"
    assert Prospects.get!(t, p.id).warmth_score == 0
  end
end
