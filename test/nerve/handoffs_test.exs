defmodule Nerve.HandoffsTest do
  use Nerve.DataCase, async: false

  alias Nerve.{Conversations, Handoffs, Notifications}

  setup do
    tenant = tenant_fixture()
    user = user_fixture(tenant, %{role: "admin"})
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
      Handoffs.create_signal(ctx.tenant, ctx.user, %{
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
      Handoffs.create_signal(ctx.tenant, ctx.user, %{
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
      Handoffs.create_signal(ctx.tenant, ctx.user, %{
        name: "Pricing",
        description: "Pricing question",
        examples: ["pricing"],
        conditions: %{"phrases" => ["pricing"]},
        assignee_user_id: ctx.user.id,
        notification_policy: %{"in_app" => true, "email" => true}
      })

    assert {:ok, edited} =
             Handoffs.update_signal(ctx.tenant, ctx.user, original.id, %{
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

    assert {:ok, deactivated} = Handoffs.deactivate_signal(ctx.tenant, ctx.user, edited.id)
    assert deactivated.version == 3
    refute deactivated.active
    assert Handoffs.list_active_signals(ctx.tenant) == []
    assert length(Handoffs.list_signal_versions(ctx.tenant, original.signal_key)) == 3
  end

  test "only the assignee can acknowledge and resolve a handoff", ctx do
    other = user_fixture(ctx.tenant)

    {:ok, signal} =
      Handoffs.create_signal(ctx.tenant, ctx.user, %{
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

  test "only a same-tenant admin can version signal policy", ctx do
    operator = user_fixture(ctx.tenant, %{role: "operator"})
    other_tenant = tenant_fixture()
    foreign_admin = user_fixture(other_tenant, %{role: "admin"})

    attrs = %{
      name: "Protected signal",
      description: "Admin-only policy",
      examples: ["please call"],
      conditions: %{"intents" => ["meeting_request"]},
      assignee_user_id: operator.id
    }

    assert {:error, :not_authorized} = Handoffs.create_signal(ctx.tenant, operator, attrs)
    assert {:error, :tenant_mismatch} = Handoffs.create_signal(ctx.tenant, foreign_admin, attrs)
    assert {:ok, _signal} = Handoffs.create_signal(ctx.tenant, ctx.user, attrs)
  end

  test "inactive signal versions remain auditable and can be explicitly reactivated", ctx do
    {:ok, signal} = create_signal(ctx, "Reactivation")
    assert {:ok, inactive} = Handoffs.deactivate_signal(ctx.tenant, ctx.user, signal.id)
    refute inactive.active
    assert :no_match = Handoffs.evaluate_reply(ctx.tenant, "Can we schedule a call?")

    assert {:ok, reactivated} =
             Handoffs.reactivate_signal(ctx.tenant, ctx.user, inactive.id)

    assert reactivated.active
    assert reactivated.version == 3
    assert [head] = Handoffs.list_signal_heads(ctx.tenant)
    assert head.id == reactivated.id
    assert length(Handoffs.list_signal_versions(ctx.tenant, signal.signal_key)) == 3
  end

  test "handoff reassignment updates ownership and records a tenant-scoped audit trail", ctx do
    {:ok, signal} = create_signal(ctx, "Assignment")
    {:ok, handoff} = trigger_case(ctx, signal, "assignment-reply")
    new_assignee = user_fixture(ctx.tenant, %{role: "operator"})

    assert {:ok, reassigned} =
             Handoffs.reassign(
               ctx.tenant,
               handoff.case.id,
               ctx.user,
               new_assignee.id,
               "load balancing"
             )

    assert reassigned.assignee_user_id == new_assignee.id
    context = Handoffs.case_context(ctx.tenant, reassigned)
    assert context.conversation.owner_user_id == new_assignee.id

    assert [%{from_user_id: from, to_user_id: to, reason: "load balancing"}] =
             context.assignment_history

    assert from == ctx.user.id
    assert to == new_assignee.id

    foreign_tenant = tenant_fixture()
    foreign_admin = user_fixture(foreign_tenant, %{role: "admin"})

    assert {:error, :tenant_mismatch} =
             Handoffs.reassign(
               ctx.tenant,
               handoff.case.id,
               foreign_admin,
               new_assignee.id,
               "cross tenant"
             )
  end

  test "concurrent retry creates one handoff case and one delivery set", ctx do
    {:ok, signal} = create_signal(ctx, "Concurrent")

    {:ok, %{message: message}} =
      Conversations.record_message(ctx.tenant, ctx.conversation, %{
        direction: "inbound",
        body: "Can we schedule a call?",
        dedup_key: "linkedin:concurrent-handoff",
        external_ref: "concurrent-handoff",
        status: "received"
      })

    {:match, ^signal, decision} =
      Handoffs.evaluate_reply(ctx.tenant, "Can we schedule a call?")

    results =
      1..2
      |> Task.async_stream(
        fn _ ->
          Handoffs.trigger(ctx.tenant, ctx.conversation, message, signal, decision)
        end,
        max_concurrency: 2,
        timeout: 10_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.all?(results, &match?({:ok, _handoff}, &1))
    handoffs = Enum.map(results, fn {:ok, handoff} -> handoff end)
    assert handoffs |> Enum.map(& &1.case.id) |> Enum.uniq() |> length() == 1
    assert Enum.sort(Enum.map(handoffs, & &1.new?)) == [false, true]
    assert handoffs |> hd() |> Map.fetch!(:deliveries) |> length() == 2
  end

  defp create_signal(ctx, suffix) do
    Handoffs.create_signal(ctx.tenant, ctx.user, %{
      name: "Meeting #{suffix}",
      description: "The prospect requests a meeting",
      examples: ["schedule a call"],
      conditions: %{"intents" => ["meeting_request"]},
      assignee_user_id: ctx.user.id
    })
  end

  defp trigger_case(ctx, signal, external_ref) do
    {:ok, %{message: message}} =
      Conversations.record_message(ctx.tenant, ctx.conversation, %{
        direction: "inbound",
        body: "Can we schedule a call?",
        dedup_key: "linkedin:#{external_ref}",
        external_ref: external_ref,
        status: "received"
      })

    {:match, ^signal, decision} =
      Handoffs.evaluate_reply(ctx.tenant, "Can we schedule a call?")

    Handoffs.trigger(ctx.tenant, ctx.conversation, message, signal, decision)
  end
end
