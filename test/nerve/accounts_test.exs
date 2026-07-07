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
end
