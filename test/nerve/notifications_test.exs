defmodule Nerve.NotificationsTest do
  use Nerve.DataCase, async: false

  alias Nerve.{Notifications, Repo, Tenancy}
  alias Nerve.Notifications.{Delivery, DeliveryWorker}

  defmodule FailingEmailAdapter do
    @behaviour Nerve.Notifications.EmailAdapter
    @impl true
    def deliver(_address, _payload), do: {:error, :forced_terminal_failure}
  end

  test "safety alerts create one in-app and one retryable email delivery exactly once" do
    tenant = tenant_fixture()
    user = user_fixture(tenant)

    assert {:ok, first} =
             Notifications.alert(
               tenant,
               "linkedin_account_paused",
               %{"reason" => "proxy_egress_mismatch"},
               "account:pause:1"
             )

    assert Enum.sort(Enum.map(first, & &1.channel)) == ["email", "in_app"]

    assert {:ok, []} =
             Notifications.alert(
               tenant,
               "linkedin_account_paused",
               %{"reason" => "proxy_egress_mismatch"},
               "account:pause:1"
             )

    assert [%{channel: "email", recipient_user_id: recipient_id}] =
             Notifications.list_pending(tenant, user.id)

    assert recipient_id == user.id
  end

  test "a mandatory delivery validation failure is returned and commits no partial alert" do
    tenant = tenant_fixture()
    _user = user_fixture(tenant)

    assert {:error, {:notification_persistence_failed, %Ecto.Changeset{}}} =
             Notifications.alert(tenant, "mandatory_alarm", %{}, "alarm:invalid",
               insert_delivery: fn changeset ->
                 {:error, Ecto.Changeset.add_error(changeset, :channel, "forced invalid")}
               end
             )

    assert delivery_count(tenant) == 0
  end

  test "a second-channel database failure rolls back the first channel and returns error" do
    tenant = tenant_fixture()
    _user = user_fixture(tenant)
    Process.put(:notification_insert_count, 0)

    insert = fn changeset ->
      case Process.get(:notification_insert_count, 0) do
        0 ->
          Process.put(:notification_insert_count, 1)
          Repo.insert(changeset, mode: :savepoint)

        _ ->
          {:error, :forced_database_failure}
      end
    end

    assert {:error, {:notification_persistence_failed, :forced_database_failure}} =
             Notifications.alert(tenant, "mandatory_alarm", %{}, "alarm:partial",
               insert_delivery: insert
             )

    assert delivery_count(tenant) == 0
  end

  test "terminal email exhaustion persists an independent in-app escalation" do
    tenant = tenant_fixture()
    _user = user_fixture(tenant)

    assert {:ok, deliveries} =
             Notifications.alert(tenant, "account_paused", %{}, "terminal:source")

    email = Enum.find(deliveries, &(&1.channel == "email"))
    previous = Application.get_env(:nerve, :notification_email_adapter)
    Application.put_env(:nerve, :notification_email_adapter, FailingEmailAdapter)
    on_exit(fn -> Application.put_env(:nerve, :notification_email_adapter, previous) end)

    assert {:error, :forced_terminal_failure} =
             DeliveryWorker.perform(%Oban.Job{
               args: %{"tenant_id" => tenant.id, "delivery_id" => email.id},
               attempt: 8,
               max_attempts: 8
             })

    assert Notifications.get_delivery!(tenant, email.id).status == "escalated"

    escalation =
      Tenancy.with_tenant(tenant, fn ->
        Repo.one!(
          from delivery in Delivery,
            where: delivery.kind == "notification_delivery_exhausted"
        )
      end)

    assert escalation.channel == "in_app"
    assert escalation.status == "delivered"
  end

  defp delivery_count(tenant) do
    Tenancy.with_tenant(tenant, fn -> Repo.aggregate(Delivery, :count) end)
  end
end
