defmodule Nerve.AccountsTest do
  use Nerve.DataCase, async: false

  alias Nerve.Accounts

  test "list_users returns only members for the current tenant" do
    tenant_a = tenant_fixture(%{name: "Workspace A"})
    tenant_b = tenant_fixture(%{name: "Workspace B"})

    admin_a = user_fixture(tenant_a, %{email: "admin-a@example.com", role: "admin"})
    operator_a = user_fixture(tenant_a, %{email: "operator-a@example.com"})
    user_fixture(tenant_b, %{email: "operator-b@example.com"})

    members = Accounts.list_users(tenant_a)

    assert Enum.map(members, & &1.id) == [admin_a.id, operator_a.id]
    assert Enum.map(members, & &1.email) == ["admin-a@example.com", "operator-a@example.com"]
    refute Enum.any?(members, &(&1.email == "operator-b@example.com"))
  end

  test "workspace roles expose expected permissions" do
    admin = %Nerve.Accounts.User{role: "admin"}
    operator = %Nerve.Accounts.User{role: "operator"}
    reviewer = %Nerve.Accounts.User{role: "reviewer"}
    viewer = %Nerve.Accounts.User{role: "viewer"}

    assert Accounts.roles() == ["admin", "operator", "reviewer", "viewer"]

    assert Accounts.can?(admin, :manage_team)
    assert Accounts.can?(admin, :review_drafts)
    assert Accounts.can?(operator, :manage_workflows)
    assert Accounts.can?(operator, :manage_prospects)
    refute Accounts.can?(operator, :review_drafts)
    assert Accounts.can?(reviewer, :review_drafts)
    refute Accounts.can?(reviewer, :manage_workflows)
    refute Accounts.can?(viewer, :manage_prospects)
  end

  test "update_user_role changes tenant-scoped member role" do
    tenant = tenant_fixture()
    member = user_fixture(tenant, %{email: "member@example.com", role: "viewer"})

    assert {:ok, updated} = Accounts.update_user_role(tenant, member, "reviewer")
    assert updated.role == "reviewer"

    assert [updated] = Accounts.list_users(tenant)
    assert updated.role == "reviewer"
  end
end
