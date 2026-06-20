defmodule Nerve.RLSIsolationTest do
  @moduledoc """
  The tenant-isolation invariant (.docs/03), exercised through Ecto as the
  nerve_app role. A query under tenant B must NEVER see tenant A's rows — the
  database enforces it, even if application code forgets to filter.
  """
  use Nerve.DataCase, async: false

  alias Nerve.Prospects
  alias Nerve.Prospects.Prospect
  alias Nerve.Tenancy

  setup do
    %{a: tenant_fixture(), b: tenant_fixture()}
  end

  test "each tenant sees only its own prospects", %{a: a, b: b} do
    pa = prospect_fixture(a)
    _pb = prospect_fixture(b)

    assert [only_a] = Prospects.list(a)
    assert only_a.id == pa.id
    assert length(Prospects.list(b)) == 1
  end

  test "a row is invisible from another tenant's context (RLS hides it)", %{a: a, b: b} do
    pa = prospect_fixture(a)

    # Same primary key, queried under tenant B's forced-RLS context → not found.
    assert Tenancy.with_tenant(b, fn -> Repo.get(Prospect, pa.id) end) == nil
    assert Tenancy.with_tenant(a, fn -> Repo.get(Prospect, pa.id) end).id == pa.id
  end

  test "WITH CHECK blocks inserting a row for another tenant", %{a: a, b: b} do
    # Attempt to insert into tenant A's context a row stamped with tenant B's id.
    assert_raise Postgrex.Error, ~r/row-level security|violates/i, fn ->
      Tenancy.with_tenant(a, fn ->
        Repo.insert!(%Prospect{
          tenant_id: b.id,
          linkedin_url: "https://linkedin.com/in/x",
          prospect_ref: "x"
        })
      end)
    end
  end
end
