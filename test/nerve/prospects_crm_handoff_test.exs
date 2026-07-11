defmodule Nerve.ProspectsCrmHandoffTest do
  use Nerve.DataCase, async: false

  alias Nerve.{Events, Prospects}

  @epoch ~U[2000-01-01 00:00:00Z]

  setup do
    tenant = tenant_fixture()
    prospect = prospect_fixture(tenant)
    %{tenant: tenant, prospect: prospect}
  end

  test "mark_sql_handoff marks the prospect SQL and writes a PII-safe event", %{
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, sql} =
      Prospects.mark_sql_handoff(tenant, prospect, %{
        "reason" => "budget_timing",
        "crm_system" => "hubspot",
        "external_crm_ref" => "HS-9182"
      })

    assert sql.status == "sql"
    assert sql.external_crm_ref == "HS-9182"
    assert sql.crm_system == "hubspot"
    assert sql.crm_sync_status == "synced"
    assert sql.crm_sync_error == nil
    assert sql.crm_synced_at
    assert sql.last_event_at
    assert Events.count_since(tenant, "sql_handoff", @epoch) == 1

    event =
      sql.prospect_ref
      |> Events.history(limit: 5)
      |> Enum.find(&(&1.event_type == "sql_handoff"))

    assert event.payload == %{
             "source" => "operator",
             "handoff_reason" => "budget_timing",
             "crm_system" => "hubspot",
             "crm_ref_state" => "linked"
           }

    refute Map.has_key?(event.payload, "external_crm_ref")
  end

  test "mark_sql_handoff rolls back prospect state when the audit event is rejected", %{
    tenant: tenant,
    prospect: prospect
  } do
    stub_pii_gate_reject("blocked")

    assert {:error, {:pii_gate_reject, "blocked"}} =
             Prospects.mark_sql_handoff(tenant, prospect, %{
               "reason" => "manual_qualification",
               "crm_system" => "hubspot",
               "external_crm_ref" => "HS-9182"
             })

    reloaded = Prospects.get!(tenant, prospect.id)
    assert reloaded.status == "suspect"
    assert reloaded.external_crm_ref == nil
    assert reloaded.crm_sync_status == "not_started"
    assert Events.count_since(tenant, "sql_handoff", @epoch) == 0
  end

  test "mark_sql_handoff without CRM ref leaves the prospect ready to sync", %{
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, sql} =
      Prospects.mark_sql_handoff(tenant, prospect, %{
        "reason" => "budget_timing",
        "crm_system" => "hubspot"
      })

    assert sql.status == "sql"
    assert sql.external_crm_ref == nil
    assert sql.crm_system == "hubspot"
    assert sql.crm_sync_status == "pending"
    assert sql.crm_synced_at == nil
  end
end
