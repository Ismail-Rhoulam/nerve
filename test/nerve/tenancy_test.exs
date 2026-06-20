defmodule Nerve.TenancyTest do
  use Nerve.DataCase, async: false

  alias Nerve.Tenancy

  test "create_tenant mints a per-tenant secret and is routable" do
    {:ok, tenant} = Tenancy.create_tenant(%{name: "Acme", slug: unique_slug()})
    assert is_binary(tenant.tenant_secret)
    assert {"cell_0", nil} = Tenancy.resolve_route(tenant)
  end

  test "the same LinkedIn URL yields different prospect_refs across tenants (unlinkable)" do
    a = tenant_fixture()
    b = tenant_fixture()
    url = "https://www.linkedin.com/in/jane-doe/"

    ref_a = Tenancy.prospect_ref(a, url)
    ref_b = Tenancy.prospect_ref(b, url)

    assert ref_a != ref_b, "per-tenant HMAC keying must make cross-tenant linkage impossible"
    # Deterministic within a tenant (and robust to URL casing / trailing slash).
    assert ref_a == Tenancy.prospect_ref(a, "https://linkedin.com/in/Jane-Doe")
  end

  test "tenant_ref uses the global key and never equals the raw id" do
    tenant = tenant_fixture()
    assert Tenancy.tenant_ref(tenant) != tenant.id
    assert Tenancy.tenant_ref(tenant) == Nerve.Crypto.tenant_ref(tenant.id)
  end
end
