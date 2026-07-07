defmodule NerveWeb.IntegrationsLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.{Prospects, Scheduler}

  setup %{conn: conn} do
    tenant = tenant_fixture(%{name: "Acme Integrations"})
    user = user_fixture(tenant)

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
    prospect(tenant, "Nora Warm", %{status: "warm"})

    other_tenant = tenant_fixture(%{name: "Other Integrations"})
    prospect(other_tenant, "Outside SQL", %{status: "sql"})

    {:ok, _view, html} = live(conn, ~p"/integrations")

    assert html =~ "Integrations"
    assert html =~ "Daily LinkedIn actions"
    assert html =~ "2 used of 30"
    assert html =~ "28"
    assert html =~ "Weekly connection requests"
    assert html =~ "1 used of 20"
    assert html =~ "19"
    assert html =~ "1 SQL-ready prospects"
    assert html =~ sql.full_name
    assert html =~ "Not synced"
    refute html =~ "Nora Warm"
    refute html =~ "Outside SQL"
  end

  defp prospect(tenant, name, lifecycle_attrs) do
    {:ok, prospect} =
      Prospects.import_suspect(tenant, %{
        full_name: name,
        linkedin_url: "https://www.linkedin.com/in/#{System.unique_integer([:positive])}",
        title: "Growth Lead",
        company_name: "Acme"
      })

    {:ok, prospect} =
      Prospects.apply_scores(tenant, prospect, %{
        fit_score: 82,
        fit_band: "priority",
        warmth_score: 55
      })

    {:ok, prospect} = Prospects.update_lifecycle(tenant, prospect, lifecycle_attrs)
    prospect
  end
end
