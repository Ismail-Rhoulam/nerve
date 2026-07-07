defmodule NerveWeb.TeamLiveTest do
  use NerveWeb.ConnCase, async: false

  setup %{conn: conn} do
    tenant = tenant_fixture(%{name: "Acme Team"})
    admin = user_fixture(tenant, %{email: "admin@example.com", role: "admin"})
    operator = user_fixture(tenant, %{email: "operator@example.com", role: "operator"})

    other_tenant = tenant_fixture(%{name: "Other Team"})
    user_fixture(other_tenant, %{email: "outsider@example.com", role: "admin"})

    %{
      conn: log_in_user(conn, tenant, admin),
      tenant: tenant,
      admin: admin,
      operator: operator
    }
  end

  test "shows tenant-scoped team members and current role", %{
    conn: conn,
    tenant: tenant,
    admin: admin,
    operator: operator
  } do
    {:ok, _view, html} = live(conn, ~p"/team")

    assert html =~ "Team"
    assert html =~ tenant.name
    assert html =~ admin.email
    assert html =~ operator.email
    assert html =~ "Signed in as Admin"
    assert html =~ "Operators"
    assert html =~ "You"
    refute html =~ "outsider@example.com"
  end
end
