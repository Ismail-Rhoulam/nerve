defmodule Nerve.NotificationsTest do
  use Nerve.DataCase, async: true

  alias Nerve.Notifications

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
end
