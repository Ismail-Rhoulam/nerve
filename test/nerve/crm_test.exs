defmodule Nerve.CRMTest do
  use Nerve.DataCase, async: false

  alias Nerve.{CRM, Events, Prospects}

  @epoch ~U[2000-01-01 00:00:00Z]

  setup do
    tenant = tenant_fixture()
    prospect = prospect_fixture(tenant)
    %{tenant: tenant, prospect: prospect}
  end

  test "configuration and test_connection expose safe mock connector status" do
    config = CRM.configuration()

    assert config.provider == "mock"
    assert config.source == :environment
    assert config.adapter == Nerve.CRM.MockAdapter
    assert config.credential_status == :not_required
    assert config.ready
    refute Map.has_key?(config, :api_token)

    assert {:ok, result} = CRM.test_connection()
    assert result.status == :ok
    assert result.message == "Mock CRM connector reachable."
  end

  test "workspace configuration overrides environment defaults and never exposes token", %{
    tenant: tenant
  } do
    assert {:ok, tenant, config} =
             CRM.update_configuration(tenant, %{
               "provider" => "hubspot",
               "api_base" => "https://api.hubapi.test",
               "api_token" => "workspace-token"
             })

    assert tenant.crm_api_token == "workspace-token"
    assert config.provider == "hubspot"
    assert config.source == :workspace
    assert config.adapter == Nerve.CRM.HubSpotAdapter
    assert config.api_base == "https://api.hubapi.test"
    assert config.credential_status == :configured
    assert config.ready
    refute Map.has_key?(config, :api_token)
  end

  test "test_connection uses workspace HubSpot credentials", %{tenant: tenant} do
    {:ok, tenant, _config} =
      CRM.update_configuration(tenant, %{
        "provider" => "hubspot",
        "api_base" => "https://api.hubapi.test",
        "api_token" => "workspace-token"
      })

    Req.Test.stub(Nerve.CRM.HubSpotAdapter, fn conn ->
      assert conn.method == "GET"
      assert conn.request_path == "/crm/v3/objects/contacts"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer workspace-token"]

      Req.Test.json(conn, %{"results" => []})
    end)

    assert {:ok, result} = CRM.test_connection(tenant)
    assert result.status == :ok
    assert result.source == :workspace
    assert result.message == "HubSpot API reachable."
  end

  test "sync_prospect creates a CRM ref and writes a safe success event", %{
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, sql} =
      Prospects.mark_sql_handoff(tenant, prospect, %{
        "reason" => "budget_timing",
        "crm_system" => "hubspot"
      })

    assert sql.crm_sync_status == "pending"
    assert sql.external_crm_ref == nil

    assert {:ok, synced} = CRM.sync_prospect(tenant, sql, %{"source" => "operator"})

    assert synced.crm_sync_status == "synced"
    assert synced.crm_system == "hubspot"
    assert synced.external_crm_ref =~ "HUB-"
    assert synced.crm_sync_error == nil
    assert synced.crm_synced_at
    assert Events.count_since(tenant, "crm_sync_succeeded", @epoch) == 1

    event =
      synced.prospect_ref
      |> Events.history(limit: 5)
      |> Enum.find(&(&1.event_type == "crm_sync_succeeded"))

    assert event.payload == %{
             "source" => "operator",
             "crm_system" => "hubspot",
             "crm_action" => "created",
             "crm_result" => "synced",
             "crm_ref_state" => "linked",
             "failure_kind" => "none"
           }

    refute Map.has_key?(event.payload, "external_crm_ref")
  end

  test "sync_prospect records a failed attempt without losing SQL state", %{
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, sql} =
      Prospects.mark_sql_handoff(tenant, prospect, %{
        "reason" => "budget_timing",
        "crm_system" => "salesforce"
      })

    assert {:error, {:sync_failed, failed}} =
             CRM.sync_prospect(tenant, sql, %{
               "source" => "operator",
               "force_failure" => true
             })

    assert failed.status == "sql"
    assert failed.crm_system == "salesforce"
    assert failed.crm_sync_status == "failed"
    assert failed.crm_sync_error == "CRM connector unavailable"
    assert Events.count_since(tenant, "crm_sync_failed", @epoch) == 1
  end

  test "crm_sync_activity exposes retry history with per-prospect attempt numbers", %{
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, sql} =
      Prospects.mark_sql_handoff(tenant, prospect, %{
        "reason" => "budget_timing",
        "crm_system" => "hubspot"
      })

    assert {:error, {:sync_failed, failed}} =
             CRM.sync_prospect(tenant, sql, %{
               "source" => "worker",
               "force_failure" => true
             })

    assert {:ok, _synced} = CRM.sync_prospect(tenant, failed, %{"source" => "operator"})

    [latest, first] = Prospects.crm_sync_activity(tenant, limit: 5)

    assert latest.event.event_type == "crm_sync_succeeded"
    assert latest.attempt == 2
    assert latest.result == "synced"
    assert latest.source == "operator"
    assert latest.action == "created"

    assert first.event.event_type == "crm_sync_failed"
    assert first.attempt == 1
    assert first.result == "failed"
    assert first.source == "worker"
    assert first.failure_kind == "connector_unavailable"
  end

  test "sync_prospect refuses non-SQL prospects", %{tenant: tenant, prospect: prospect} do
    assert {:error, :not_sql} = CRM.sync_prospect(tenant, prospect)
    assert Prospects.get!(tenant, prospect.id).crm_sync_status == "not_started"
  end

  test "enqueue_sync schedules one durable CRM job for a pending SQL prospect", %{
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, sql} =
      Prospects.mark_sql_handoff(tenant, prospect, %{
        "reason" => "budget_timing",
        "crm_system" => "hubspot"
      })

    assert {:ok, _job} = CRM.enqueue_sync(tenant, sql)
    assert {:ok, _conflict_or_job} = CRM.enqueue_sync(tenant, sql)

    assert_enqueued(
      worker: Nerve.CRM.SyncWorker,
      args: %{tenant_id: tenant.id, prospect_id: sql.id}
    )

    assert length(crm_jobs(tenant.id, sql.id)) == 1
  end

  test "enqueue_sync skips prospects that are already linked to CRM", %{
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, sql} =
      Prospects.mark_sql_handoff(tenant, prospect, %{
        "reason" => "budget_timing",
        "crm_system" => "hubspot",
        "external_crm_ref" => "HS-9182"
      })

    assert sql.crm_sync_status == "synced"
    assert {:ok, :skipped} = CRM.enqueue_sync(tenant, sql)
    assert crm_jobs(tenant.id, sql.id) == []
  end

  test "SyncWorker syncs a pending SQL prospect and records success", %{
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, sql} =
      Prospects.mark_sql_handoff(tenant, prospect, %{
        "reason" => "budget_timing",
        "crm_system" => "hubspot"
      })

    assert :ok =
             perform_job(Nerve.CRM.SyncWorker, %{
               tenant_id: tenant.id,
               prospect_id: sql.id
             })

    synced = Prospects.get!(tenant, sql.id)
    assert synced.crm_sync_status == "synced"
    assert synced.external_crm_ref =~ "HUB-"
    assert Events.count_since(tenant, "crm_sync_succeeded", @epoch) == 1
  end

  defp crm_jobs(tenant_id, prospect_id) do
    [worker: Nerve.CRM.SyncWorker, args: %{tenant_id: tenant_id, prospect_id: prospect_id}]
    |> Oban.Job.query()
    |> Repo.all()
  end
end
