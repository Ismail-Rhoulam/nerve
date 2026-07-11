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

  test "update_crm_settings persists workspace CRM settings without overwriting blank tokens" do
    tenant = tenant_fixture()

    assert {:ok, tenant} =
             Tenancy.update_crm_settings(tenant, %{
               provider: "hubspot",
               api_base: "https://api.hubapi.test",
               api_token: "workspace-token"
             })

    assert tenant.crm_provider == "hubspot"
    assert tenant.crm_api_base == "https://api.hubapi.test"
    assert tenant.crm_api_token == "workspace-token"
    assert tenant.crm_configured_at

    assert {:ok, tenant} =
             Tenancy.update_crm_settings(tenant, %{
               provider: "hubspot",
               api_base: "https://api2.hubapi.test",
               api_token: ""
             })

    assert tenant.crm_api_base == "https://api2.hubapi.test"
    assert tenant.crm_api_token == "workspace-token"

    assert {:ok, tenant} = Tenancy.update_crm_settings(tenant, %{provider: "mock"})
    assert tenant.crm_provider == "mock"
    assert tenant.crm_api_base == nil
    assert tenant.crm_api_token == nil
  end
end
