defmodule Nerve.HandoffsTest do
  use Nerve.DataCase, async: true

  alias Nerve.{Conversations, Handoffs, Notifications}

  setup do
    tenant = tenant_fixture()
    user = user_fixture(tenant)
    prospect = prospect_fixture(tenant)

    {:ok, conversation} =
      Conversations.get_or_create(tenant, %{
        prospect_id: prospect.id,
        campaign_id: nil,
        owner_type: "automation",
        status: "active"
      })

    %{tenant: tenant, user: user, prospect: prospect, conversation: conversation}
  end

  test "configured meeting signal atomically transfers ownership and creates notifications",
       ctx do
    {:ok, signal} =
      Handoffs.create_signal(ctx.tenant, %{
        name: "Meeting requested",
        description: "The prospect asks to schedule a meeting",
        examples: ["can we schedule a meeting", "send me your calendar"],
        assignee_user_id: ctx.user.id
      })

    {:ok, %{message: message}} =
      Conversations.record_message(ctx.tenant, ctx.conversation, %{
        direction: "inbound",
        body: "This is interesting, can we schedule a meeting next week?",
        dedup_key: "linkedin:reply:1",
        external_ref: "reply-1",
        status: "received"
      })

    assert {:match, ^signal, decision} =
             Handoffs.evaluate_reply(ctx.tenant, "Can we schedule a meeting next week?")

    assert {:ok, handoff} =
             Handoffs.trigger(ctx.tenant, ctx.conversation, message, signal, decision)

    assert handoff.case.status == "open"
    assert handoff.conversation.owner_type == "human"
    assert handoff.conversation.owner_user_id == ctx.user.id
    assert handoff.conversation.status == "handed_off"
    assert Enum.sort(Enum.map(handoff.deliveries, & &1.channel)) == ["email", "in_app"]

    assert [%{channel: "email", status: "pending"}] =
             Notifications.list_pending(ctx.tenant, ctx.user.id)
  end

  test "non-matching replies remain automated", ctx do
    {:ok, _signal} =
      Handoffs.create_signal(ctx.tenant, %{
        name: "Meeting requested",
        description: "The prospect asks to schedule a meeting",
        examples: ["schedule a meeting"],
        assignee_user_id: ctx.user.id
      })

    assert :no_match = Handoffs.evaluate_reply(ctx.tenant, "Thanks for the information")
    assert Conversations.get!(ctx.tenant, ctx.conversation.id).owner_type == "automation"
  end

  test "signal edits and deactivation create an auditable version chain", ctx do
    {:ok, original} =
      Handoffs.create_signal(ctx.tenant, %{
        name: "Pricing",
        description: "Pricing question",
        examples: ["pricing"],
        conditions: %{"phrases" => ["pricing"]},
        assignee_user_id: ctx.user.id,
        notification_policy: %{"in_app" => true, "email" => true}
      })

    assert {:ok, edited} =
             Handoffs.update_signal(ctx.tenant, original.id, %{
               description: "Pricing or commercial terms",
               examples: ["pricing", "commercial terms"],
               conditions: %{"phrases" => ["pricing", "commercial terms"]},
               notification_policy: %{"in_app" => true, "email" => false}
             })

    assert edited.version == 2
    assert edited.signal_key == original.signal_key
    assert edited.supersedes_id == original.id
    assert edited.active
    assert [^edited] = Handoffs.list_active_signals(ctx.tenant)

    assert [v2, v1] = Handoffs.list_signal_versions(ctx.tenant, original.signal_key)
    assert v2.id == edited.id
    assert v1.id == original.id
    refute v1.active

    assert {:ok, deactivated} = Handoffs.deactivate_signal(ctx.tenant, edited.id)
    assert deactivated.version == 3
    refute deactivated.active
    assert Handoffs.list_active_signals(ctx.tenant) == []
    assert length(Handoffs.list_signal_versions(ctx.tenant, original.signal_key)) == 3
  end

  test "only the assignee can acknowledge and resolve a handoff", ctx do
    other = user_fixture(ctx.tenant)

    {:ok, signal} =
      Handoffs.create_signal(ctx.tenant, %{
        name: "Pricing",
        description: "The prospect asks about pricing",
        examples: ["pricing"],
        assignee_user_id: ctx.user.id
      })

    {:ok, %{message: message}} =
      Conversations.record_message(ctx.tenant, ctx.conversation, %{
        direction: "inbound",
        body: "Please send pricing",
        dedup_key: "linkedin:reply:2",
        status: "received"
      })

    {:match, ^signal, decision} = Handoffs.evaluate_reply(ctx.tenant, "Please send pricing")
    {:ok, handoff} = Handoffs.trigger(ctx.tenant, ctx.conversation, message, signal, decision)

    assert {:error, :not_assignee} = Handoffs.acknowledge(ctx.tenant, handoff.case.id, other.id)
    assert {:ok, acknowledged} = Handoffs.acknowledge(ctx.tenant, handoff.case.id, ctx.user.id)
    assert acknowledged.status == "acknowledged"

    assert {:ok, resolved} = Handoffs.resolve(ctx.tenant, handoff.case.id, ctx.user.id, "resume")
    assert resolved.case.status == "resolved"
    assert resolved.conversation.owner_type == "automation"
    assert resolved.conversation.status == "active"
  end
end
