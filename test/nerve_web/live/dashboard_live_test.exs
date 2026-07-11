defmodule NerveWeb.DashboardLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.Scheduler

  setup %{conn: conn} do
    tenant = tenant_fixture(%{name: "Acme Dashboard"})
    user = user_fixture(tenant)

    %{
      conn: log_in_user(conn, tenant, user),
      tenant: tenant
    }
  end

  test "shows LinkedIn quota safety status", %{conn: conn, tenant: tenant} do
    assert :ok = Scheduler.reserve(tenant.id, :follow)
    assert :ok = Scheduler.reserve(tenant.id, :connection_request)

    {:ok, _view, html} = live(conn, ~p"/")

    assert html =~ "LinkedIn safety"
    assert html =~ "28/30"
    assert html =~ "19/20"
    assert html =~ "Safe to run"
  end
end
