defmodule Nerve.ProspectIntelligenceTest do
  use Nerve.DataCase, async: false

  alias Nerve.Prospects

  test "provenance-backed intelligence is isolated by forced RLS" do
    tenant = tenant_fixture()
    other_tenant = tenant_fixture()
    prospect = prospect_fixture(tenant)

    assert {:ok, fact} =
             Prospects.add_intelligence(tenant, prospect, %{
               fact_type: "recent_post",
               fact_data: %{"topic" => "revenue operations"},
               source_type: "linkedin_post",
               source_url: "https://www.linkedin.com/posts/example",
               fresh_until: DateTime.add(DateTime.utc_now(), 7, :day)
             })

    assert fact.tenant_id == tenant.id
    assert fact.prospect_id == prospect.id
    assert [stored] = Prospects.list_intelligence(tenant, prospect)
    assert stored.fact_data == %{"topic" => "revenue operations"}
    assert stored.source_url == "https://www.linkedin.com/posts/example"

    assert Prospects.list_intelligence(other_tenant, prospect) == []
  end
end
