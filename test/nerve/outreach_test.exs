defmodule Nerve.OutreachTest do
  @moduledoc "The human approval gate + reply classification → SQL handoff (.docs/02, .docs/04)."
  use Nerve.DataCase, async: false

  alias Nerve.{Outreach, Prospects, Events}

  @epoch ~U[2000-01-01 00:00:00Z]

  setup do
    tenant = tenant_fixture()
    user = user_fixture(tenant)
    prospect = prospect_fixture(tenant)
    %{tenant: tenant, user: user, prospect: prospect}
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

  test "rejecting an already-resolved draft is rejected by the state machine", %{
    tenant: t,
    user: u,
    prospect: p
  } do
    {:ok, draft} = Outreach.create_draft(t, p, "message", "draft")
    {:ok, _approved} = Outreach.approve_draft(t, draft.id, %{"body" => "approved"}, u.id)

    assert {:error, %Ecto.Changeset{}} = Outreach.reject_draft(t, draft.id, u.id)
  end

  test "a buying-intent reply fires the SQL handoff and stops the thread", %{
    tenant: t,
    prospect: p
  } do
    {:ok, :buying_intent} =
      Outreach.record_reply(t, p, nil, "What's your pricing? Can we book a demo next week?")

    assert Events.count_since(t, "sql_handoff", @epoch) == 1
    assert Prospects.get!(t, p.id).status == "sql"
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
