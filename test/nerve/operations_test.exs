defmodule Nerve.OperationsTest do
  use Nerve.DataCase, async: false

  alias Nerve.{Operations, Outreach, Prospects, Workflows}

  setup do
    tenant = tenant_fixture()
    user = user_fixture(tenant)
    %{tenant: tenant, user: user}
  end

  test "snapshot combines quota, approval, workflow, and CRM blockers", %{
    tenant: tenant
  } do
    review_prospect = scored_prospect(tenant, "Nadia Review")
    {:ok, draft} = Outreach.create_draft(tenant, review_prospect, "message", "Draft to review")

    paused_prospect = scored_prospect(tenant, "Omar Paused")
    {:ok, _state} = Workflows.start_from_queue(tenant, paused_prospect)
    {:ok, _paused} = Workflows.pause_from_queue(tenant, paused_prospect)

    failed_crm = sql_prospect(tenant, "Lina CRM")

    {:ok, _failed} =
      Prospects.record_crm_sync_failure(tenant, failed_crm, %{
        "crm_system" => "hubspot",
        "failure_kind" => "auth_failed",
        "crm_sync_error" => "Token expired"
      })

    snapshot = Operations.snapshot(tenant)

    assert snapshot.health == :blocked
    assert snapshot.health_label == "Blocked"
    assert snapshot.pending_reviews_count == 1
    assert snapshot.crm_failed_count == 1
    assert snapshot.workflow_counts.paused == 1

    assert Enum.any?(snapshot.blockers, &(&1.path == "/approvals/#{draft.id}"))
    assert Enum.any?(snapshot.blockers, &(&1.title == "Workflow paused"))
    assert Enum.any?(snapshot.blockers, &(&1.title == "CRM sync failed"))

    assert [activity] = snapshot.crm_activity
    assert activity.prospect.id == failed_crm.id
    assert activity.result == "failed"
    assert activity.failure_kind == "auth_failed"
  end

  test "snapshot is healthy when there are no queued blockers", %{tenant: tenant} do
    snapshot = Operations.snapshot(tenant)

    assert snapshot.health == :healthy
    assert snapshot.blockers == []
    assert snapshot.pending_reviews_count == 0
    assert snapshot.crm_queue_count == 0
  end

  defp scored_prospect(tenant, name) do
    prospect = prospect_fixture(tenant, %{full_name: name})

    {:ok, prospect} =
      Prospects.apply_scores(tenant, prospect, %{
        fit_score: 84,
        fit_band: "priority",
        warmth_score: 42
      })

    prospect
  end

  defp sql_prospect(tenant, name) do
    prospect = scored_prospect(tenant, name)

    {:ok, prospect} =
      Prospects.mark_sql_handoff(tenant, prospect, %{
        "reason" => "budget_timing",
        "crm_system" => "hubspot"
      })

    prospect
  end
end
