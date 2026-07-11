defmodule NerveWeb.TeamLiveTest do
  use NerveWeb.ConnCase, async: false

  setup %{conn: conn} do
    tenant = tenant_fixture(%{name: "Acme Team"})
    admin = user_fixture(tenant, %{email: "admin@example.com", role: "admin"})
    operator = user_fixture(tenant, %{email: "operator@example.com", role: "operator"})
    reviewer = user_fixture(tenant, %{email: "reviewer@example.com", role: "reviewer"})
    viewer = user_fixture(tenant, %{email: "viewer@example.com", role: "viewer"})

    other_tenant = tenant_fixture(%{name: "Other Team"})
    user_fixture(other_tenant, %{email: "outsider@example.com", role: "admin"})

    %{
      conn: log_in_user(conn, tenant, admin),
      tenant: tenant,
      admin: admin,
      operator: operator,
      reviewer: reviewer,
      viewer: viewer
    }
  end

  test "shows tenant-scoped team members and current role", %{
    conn: conn,
    tenant: tenant,
    admin: admin,
    operator: operator,
    reviewer: reviewer,
    viewer: viewer
  } do
    {:ok, _view, html} = live(conn, ~p"/team")

    assert html =~ "Team"
    assert html =~ tenant.name
    assert html =~ admin.email
    assert html =~ operator.email
    assert html =~ reviewer.email
    assert html =~ viewer.email
    assert html =~ "Signed in as Admin"
    assert html =~ "Operators"
    assert html =~ "Reviewers"
    assert html =~ "Viewer"
    assert html =~ "You"
    refute html =~ "outsider@example.com"
  end

  test "admin can update another member role", %{conn: conn, tenant: tenant, viewer: viewer} do
    {:ok, view, html} = live(conn, ~p"/team")

    assert html =~ "viewer@example.com"

    view
    |> form("#role-#{viewer.id}", %{"_id" => viewer.id, "role" => "reviewer"})
    |> render_submit()

    [updated] = Enum.filter(Nerve.Accounts.list_users(tenant), &(&1.id == viewer.id))
    assert updated.role == "reviewer"
    assert render(view) =~ "Role updated."
  end

  test "operator cannot update team roles", %{
    conn: conn,
    tenant: tenant,
    operator: operator,
    viewer: viewer
  } do
    conn = log_in_user(conn, tenant, operator)
    {:ok, view, html} = live(conn, ~p"/team")

    refute html =~ "role-#{viewer.id}"

    render_submit(view, "update_role", %{"_id" => viewer.id, "role" => "reviewer"})

    [unchanged] = Enum.filter(Nerve.Accounts.list_users(tenant), &(&1.id == viewer.id))
    assert unchanged.role == "viewer"
    assert render(view) =~ "You do not have permission"
  end
end
