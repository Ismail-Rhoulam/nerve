defmodule Nerve.TargetingTest do
  use Nerve.DataCase, async: false

  alias Nerve.Targeting

  setup do
    %{tenant: tenant_fixture()}
  end

  test "creates an active ICP that has at least one signal source", %{tenant: t} do
    assert {:ok, icp} =
             Targeting.create_icp(t, %{
               name: "Growth leaders",
               targeting: %{"titles" => ["head of growth"]},
               signals: %{"topics" => ["revops"]}
             })

    assert icp.status == "active"
    assert length(Targeting.list_active(t)) == 1
  end

  test "readiness and sourcing plan explain how actionable an ICP is", %{tenant: t} do
    assert {:ok, icp} =
             Targeting.create_icp(t, %{
               name: "Enterprise growth",
               targeting: %{
                 "titles" => ["Head of Growth"],
                 "seniority" => "director",
                 "industries" => ["SaaS"],
                 "geos" => ["Spain"],
                 "company_size_bands" => ["51-200"]
               },
               signals: %{
                 "post_urls" => ["https://www.linkedin.com/posts/abc"],
                 "account_urls" => ["https://www.linkedin.com/company/acme"],
                 "topics" => ["product-led growth"]
               }
             })

    readiness = Targeting.readiness(icp)
    assert readiness.score == 100
    assert readiness.level == :strong
    assert readiness.ready
    assert readiness.source_count == 3
    assert readiness.gaps == []

    assert [
             %{method: "post_engagers", count: 1},
             %{method: "account_activity", count: 1},
             %{method: "people_search", count: 1}
           ] = Targeting.sourcing_plan(icp)
  end

  test "rejects an ICP with no signal source (it could discover no one)", %{tenant: t} do
    assert {:error, changeset} = Targeting.create_icp(t, %{name: "Empty", signals: %{}})
    assert errors_on(changeset)[:signals]
  end
end
