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

  test "rejects an ICP with no signal source (it could discover no one)", %{tenant: t} do
    assert {:error, changeset} = Targeting.create_icp(t, %{name: "Empty", signals: %{}})
    assert errors_on(changeset)[:signals]
  end
end
