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
    assert icp.active
    assert icp.version == 1
    assert icp.profile_id
    assert icp.fit_threshold == 70
    assert length(Targeting.list_active(t)) == 1
  end

  test "editing creates an immutable successor and leaves exactly one active version", %{
    tenant: t
  } do
    {:ok, v1} =
      Targeting.create_icp(t, %{name: "Growth", signals: %{"topics" => ["growth"]}})

    assert {:ok, v2} =
             Targeting.update_icp(t, v1, %{
               fit_threshold: 85,
               fit_weights: %{"intent_signals" => 25}
             })

    assert v2.profile_id == v1.profile_id
    assert v2.version == 2
    assert v2.fit_threshold == 85
    assert v2.fit_weights == %{"intent_signals" => 25}
    assert [active] = Targeting.list_active(t)
    assert active.id == v2.id
    refute Targeting.get_icp!(t, v1.id).active
  end

  test "rejects an ICP with no signal source (it could discover no one)", %{tenant: t} do
    assert {:error, changeset} = Targeting.create_icp(t, %{name: "Empty", signals: %{}})
    assert errors_on(changeset)[:signals]
  end
end
