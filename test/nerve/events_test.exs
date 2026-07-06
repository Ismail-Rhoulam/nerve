defmodule Nerve.EventsTest do
  @moduledoc """
  Plane B write path: append goes through the PII Gate, lands in the append-only
  hypertable with a score snapshot, is fail-closed on reject, and cannot be mutated.
  """
  use Nerve.DataCase, async: false

  alias Nerve.Events
  alias Nerve.Events.Event
  alias Nerve.Tenancy

  setup do
    %{tenant: tenant_fixture()}
  end

  test "append writes a PII-free event with a score snapshot", %{tenant: tenant} do
    assert {:ok, event} =
             Events.append(%{
               tenant: tenant,
               prospect_ref: "pref-1",
               event_type: "connection_accepted",
               payload: %{"employee_band" => "11–50"},
               fit_score: 82,
               warmth_score: 40
             })

    assert event.tenant_ref == Tenancy.tenant_ref(tenant)
    assert event.fit_score == 82
    assert event.warmth_score == 40
    refute event.tenant_ref == tenant.id, "raw tenant_id must never appear in Plane B"
  end

  test "append is fail-closed when the gate rejects", %{tenant: tenant} do
    stub_pii_gate_reject("PII in 'note': ['PERSON']")

    assert {:error, {:pii_gate_reject, reason}} =
             Events.append(%{
               tenant: tenant,
               event_type: "comment_drafted",
               payload: %{"note" => "Jane Doe"}
             })

    assert reason =~ "PII"
    # Nothing was written.
    assert Events.count_since(tenant, "comment_drafted", ~U[2000-01-01 00:00:00Z]) == 0
  end

  test "workflow audit events are part of the closed catalog", %{tenant: tenant} do
    assert {:ok, event} =
             Events.append(%{
               tenant: tenant,
               prospect_ref: "pref-1",
               event_type: "workflow_started",
               payload: %{
                 "source" => "operator_queue",
                 "stage" => "follow",
                 "workflow_status" => "running"
               }
             })

    assert event.event_type == "workflow_started"
    assert event.payload["stage"] == "follow"
  end

  test "events are append-only: UPDATE and DELETE are rejected", %{tenant: tenant} do
    {:ok, _} = Events.append(%{tenant: tenant, event_type: "followed", payload: %{}})

    assert_raise Postgrex.Error, fn ->
      Repo.update_all(Event, set: [event_type: "deal_won"])
    end

    assert_raise Postgrex.Error, fn ->
      Repo.delete_all(Event)
    end
  end

  test "unknown event types never reach the DB (catalog is closed)", %{tenant: tenant} do
    assert {:error, %Ecto.Changeset{}} =
             Events.append(%{tenant: tenant, event_type: "not_a_real_event", payload: %{}})
  end
end
