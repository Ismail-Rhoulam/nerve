defmodule Nerve.ActionAttemptsTest do
  use Nerve.DataCase, async: false

  alias Nerve.{ActionAttempts, LinkedIn}

  setup do
    tenant = tenant_fixture()

    {:ok, account} =
      LinkedIn.create_account(tenant, %{name: "Founder", timezone: tenant.timezone})

    %{tenant: tenant, account: account}
  end

  test "idempotency keys are unique per LinkedIn account", %{tenant: tenant, account: account} do
    attrs = %{
      linkedin_account_id: account.id,
      action_type: "message",
      idempotency_key: "send-message-prospect-123"
    }

    assert {:ok, attempt} = ActionAttempts.create_attempt(tenant, attrs)
    assert attempt.outcome == "reserved"

    assert {:error, changeset} = ActionAttempts.create_attempt(tenant, attrs)
    assert "has already been taken" in errors_on(changeset).linkedin_account_id
  end

  test "records explicit certain and uncertain outcomes", %{tenant: tenant, account: account} do
    {:ok, attempt} =
      ActionAttempts.create_attempt(tenant, %{
        linkedin_account_id: account.id,
        action_type: "connection_request",
        idempotency_key: "connection-request-prospect-123"
      })

    assert {:ok, dispatched} = ActionAttempts.mark_dispatched(tenant, attempt)
    assert dispatched.dispatched_at

    assert {:ok, resolved} =
             ActionAttempts.resolve(tenant, dispatched, "outcome_unknown", %{
               error_reason: "response lost after final click",
               external_evidence: %{"last_step" => "clicked_send"}
             })

    assert resolved.outcome == "outcome_unknown"
    assert resolved.resolved_at
    assert resolved.external_evidence["last_step"] == "clicked_send"

    assert {:error, :already_resolved} =
             ActionAttempts.resolve(tenant, resolved, "succeeded")
  end

  test "the same key may be used by a different account", %{tenant: tenant, account: account} do
    {:ok, second} = LinkedIn.create_account(tenant, %{name: "Second", timezone: tenant.timezone})

    for linked_account <- [account, second] do
      assert {:ok, _} =
               ActionAttempts.create_attempt(tenant, %{
                 linkedin_account_id: linked_account.id,
                 action_type: "follow",
                 idempotency_key: "follow-prospect-123456"
               })
    end
  end
end
