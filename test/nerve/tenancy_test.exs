defmodule Nerve.TenancyTest do
  use Nerve.DataCase, async: false

  alias Nerve.{Repo, Tenancy}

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

  test "SQL rejects a suppression whose prospect belongs to another tenant" do
    tenant = tenant_fixture()
    foreign_tenant = tenant_fixture()
    foreign_prospect = prospect_fixture(foreign_tenant)

    assert_raise Postgrex.Error, fn ->
      Tenancy.with_tenant(tenant, fn ->
        Repo.query!(
          """
          INSERT INTO prospect_suppressions
            (id, tenant_id, prospect_id, scope, reason, inserted_at)
          VALUES ($1, $2, $3, 'all_automation', 'opt_out', now())
          """,
          [
            Ecto.UUID.dump!(Ecto.UUID.generate()),
            Ecto.UUID.dump!(tenant.id),
            Ecto.UUID.dump!(foreign_prospect.id)
          ]
        )
      end)
    end
  end

  test "SQL rejects an action attempt whose prospect belongs to another tenant" do
    tenant = tenant_fixture()
    account = linkedin_account_fixture(tenant)
    foreign_tenant = tenant_fixture()
    foreign_prospect = prospect_fixture(foreign_tenant)

    assert_raise Postgrex.Error, fn ->
      Tenancy.with_tenant(tenant, fn ->
        Repo.query!(
          """
          INSERT INTO action_attempts
            (id, tenant_id, linkedin_account_id, prospect_id, action_type,
             idempotency_key, outcome, request_params, authorization_snapshot,
             external_evidence, reserved_at, inserted_at, updated_at)
          VALUES
            ($1, $2, $3, $4, 'follow', $5, 'reserved', '{}'::jsonb,
             '{}'::jsonb, '{}'::jsonb, now(), now(), now())
          """,
          [
            Ecto.UUID.dump!(Ecto.UUID.generate()),
            Ecto.UUID.dump!(tenant.id),
            Ecto.UUID.dump!(account.id),
            Ecto.UUID.dump!(foreign_prospect.id),
            "cross-tenant-#{System.unique_integer([:positive])}"
          ]
        )
      end)
    end
  end
end
