defmodule Nerve.InboxTest do
  use Nerve.DataCase, async: false

  alias Nerve.{Conversations, Events, Inbox, Prospects, Workflows}

  @boundaries [
    :automation_halted,
    :reply_event_recorded,
    :warmth_scored,
    :effects_applied,
    :before_complete
  ]

  setup do
    Req.Test.stub(Nerve.Scoring.Client, fn conn ->
      Req.Test.json(conn, %{
        "warmth_score" => 20,
        "eligible" => false,
        "priority" => false
      })
    end)

    tenant = tenant_fixture()
    account = linkedin_account_fixture(tenant)
    campaign = active_campaign_fixture(tenant, %{linkedin_account: account})
    prospect = prospect_fixture(tenant)
    {:ok, prospect} = Prospects.apply_scores(tenant, prospect, %{fit_score: 80})
    {:ok, _state} = Workflows.start_campaign_prospect(tenant, campaign, prospect)

    %{tenant: tenant, account: account, prospect: prospect}
  end

  for boundary <- @boundaries do
    test "retry resumes exactly once after #{boundary}", ctx do
      boundary = unquote(boundary)
      external_ref = "failure-#{boundary}-#{System.unique_integer([:positive])}"
      message = inbound(ctx.prospect, external_ref)

      assert {:error, {:forced_boundary, ^boundary}} =
               Inbox.process_message(ctx.tenant, ctx.account, message,
                 after_boundary: fn
                   ^boundary -> {:error, {:forced_boundary, boundary}}
                   _other -> :ok
                 end
               )

      assert {:ok, :no_handoff} =
               Inbox.process_message(ctx.tenant, ctx.account, message)

      stored =
        Conversations.get_message_by_dedup(ctx.tenant, "linkedin:#{external_ref}")

      assert stored.processing_state == "completed"
      assert stored.processing_result == "no_handoff"
      assert stored.processing_attempts == 2
      assert is_nil(stored.processing_error)

      assert Events.count_since(ctx.tenant, "message_replied", ~U[2000-01-01 00:00:00Z]) == 1
    end
  end

  defp inbound(prospect, external_ref) do
    %{
      "participant_profile_url" => prospect.linkedin_url,
      "external_ref" => external_ref,
      "body" => "Thanks for the information.",
      "occurred_at" => DateTime.to_iso8601(DateTime.utc_now())
    }
  end
end
