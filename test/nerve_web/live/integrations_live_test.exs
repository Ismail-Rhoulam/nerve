defmodule NerveWeb.IntegrationsLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.{Prospects, Scheduler, Tenancy}

  setup %{conn: conn} do
    tenant = tenant_fixture(%{name: "Acme Integrations"})
    user = user_fixture(tenant, %{role: "admin"})

    %{
      conn: log_in_user(conn, tenant, user),
      tenant: tenant
    }
  end

  test "shows LinkedIn quota snapshot and tenant-scoped CRM handoff queue", %{
    conn: conn,
    tenant: tenant
  } do
    assert :ok = Scheduler.reserve(tenant.id, :follow)
    assert :ok = Scheduler.reserve(tenant.id, :connection_request)

    sql = prospect(tenant, "Jane SQL", %{status: "sql", last_event_at: DateTime.utc_now()})

    linked =
      prospect(tenant, "Lina CRM", %{
        status: "sql",
        external_crm_ref: "HS-100",
        last_event_at: DateTime.utc_now()
      })

    prospect(tenant, "Nora Warm", %{status: "warm"})

    other_tenant = tenant_fixture(%{name: "Other Integrations"})
    prospect(other_tenant, "Outside SQL", %{status: "sql"})

    {:ok, _view, html} = live(conn, ~p"/integrations")

    assert html =~ "Integrations"
    assert html =~ "CRM configuration"
    assert html =~ "Mock connector"
    assert html =~ "MockAdapter"
    assert html =~ "Environment default"
    assert html =~ "Not required"
    assert html =~ "Ready"
    assert html =~ "Not tested"
    assert html =~ "Daily LinkedIn actions"
    assert html =~ "2 used of 30"
    assert html =~ "28"
    assert html =~ "Weekly connection requests"
    assert html =~ "1 used of 20"
    assert html =~ "19"
    assert html =~ "2 SQL-ready prospects"
    assert html =~ sql.full_name
    assert html =~ linked.full_name
    assert html =~ "Will be created"
    assert html =~ "Ready to sync"
    assert html =~ "HS-100"
    assert html =~ "Synced"
    refute html =~ "Nora Warm"
    refute html =~ "Outside SQL"
  end

  test "admin can sync a SQL-ready prospect from integrations", %{conn: conn, tenant: tenant} do
    sql = prospect(tenant, "Jane Sync", %{status: "sql", last_event_at: DateTime.utc_now()})

    {:ok, view, html} = live(conn, ~p"/integrations")

    assert html =~ "Ready to sync"

    render_click(view, "sync_crm", %{"id" => sql.id})

    synced = Prospects.get!(tenant, sql.id)
    assert synced.crm_sync_status == "synced"
    assert synced.external_crm_ref =~ "HUB-"

    html = render(view)
    assert html =~ "Synced Jane Sync to CRM."
    assert html =~ synced.external_crm_ref
    assert html =~ "Synced"
    assert html =~ "CRM sync history"
    assert html =~ "Recent sync attempts"
    assert html =~ "Success"
    assert html =~ "Created"
    assert html =~ "Attempt 1"
    assert html =~ "Operator"
  end

  test "admin can test CRM connection from integrations", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/integrations")

    assert html =~ "Not tested"

    render_click(view, "test_crm_connection")

    html = render(view)
    assert html =~ "CRM connector is reachable."
    assert html =~ "Mock CRM connector reachable."
    assert html =~ "Reachable"
  end

  test "admin can persist workspace CRM configuration without exposing the token", %{
    conn: conn,
    tenant: tenant
  } do
    {:ok, view, html} = live(conn, ~p"/integrations")

    assert html =~ "Environment default"

    render_submit(view, "save_crm_configuration", %{
      "crm" => %{
        "provider" => "hubspot",
        "api_base" => "https://api.hubapi.test",
        "api_token" => "workspace-token"
      }
    })

    html = render(view)
    assert html =~ "CRM configuration saved."
    assert html =~ "Hubspot connector"
    assert html =~ "Workspace settings"
    assert html =~ "Configured"
    assert html =~ "Leave blank to keep current token"
    refute html =~ "workspace-token"

    tenant = Tenancy.get_tenant!(tenant.id)
    assert tenant.crm_provider == "hubspot"
    assert tenant.crm_api_base == "https://api.hubapi.test"
    assert tenant.crm_api_token == "workspace-token"
  end

  defp prospect(tenant, name, lifecycle_attrs) do
    {:ok, prospect} =
      Prospects.import_suspect(tenant, %{
        full_name: name,
        linkedin_url: "https://www.linkedin.com/in/#{System.unique_integer([:positive])}",
        title: "Growth Lead",
        company_name: "Acme",
        external_crm_ref: lifecycle_attrs[:external_crm_ref],
        crm_system: lifecycle_attrs[:crm_system] || "hubspot"
      })

    {:ok, prospect} =
      Prospects.apply_scores(tenant, prospect, %{
        fit_score: 82,
        fit_band: "priority",
        warmth_score: 55
      })

    if lifecycle_attrs[:status] == "sql" do
      {:ok, prospect} =
        Prospects.mark_sql_handoff(tenant, prospect, %{
          "reason" => "budget_timing",
          "crm_system" => lifecycle_attrs[:crm_system] || "hubspot",
          "external_crm_ref" => lifecycle_attrs[:external_crm_ref]
        })

      prospect
    else
      {:ok, prospect} = Prospects.update_lifecycle(tenant, prospect, lifecycle_attrs)
      prospect
    end
  end
end
