defmodule Nerve.Notifications do
  @moduledoc "Tenant-scoped in-app and retryable email notification delivery."
  use Boundary,
    deps: [Nerve, Nerve.Repo, Nerve.Tenancy],
    exports: [Delivery, DeliveryWorker]

  import Ecto.Query
  alias Nerve.{Repo, Tenancy}
  alias Nerve.Tenancy.Tenant
  alias Nerve.Notifications.Delivery

  def topic(%Tenant{id: id}), do: "notifications:tenant:#{id}"

  def create_deliveries!(tenant_id, case_id, recipient, policy) do
    enabled_channels(policy)
    |> Enum.map(fn channel ->
      %Delivery{}
      |> Delivery.changeset(%{
        tenant_id: tenant_id,
        handoff_case_id: case_id,
        recipient_user_id: recipient.id,
        recipient_address: if(channel == "email", do: recipient.email),
        channel: channel
      })
      |> Repo.insert!()
    end)
  end

  def get_delivery!(%Tenant{} = tenant, id) do
    Tenancy.with_tenant(tenant, fn -> Repo.get!(Delivery, id) end)
  end

  def enqueue_email(%Tenant{} = tenant, %Delivery{channel: "email"} = delivery) do
    %{tenant_id: tenant.id, delivery_id: delivery.id}
    |> Nerve.Notifications.DeliveryWorker.new()
    |> Oban.insert()
  end

  def list_pending(%Tenant{} = tenant, user_id) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from d in Delivery,
          where: d.recipient_user_id == ^user_id and d.status == "pending",
          order_by: [desc: d.inserted_at]
      )
    end)
  end

  def deliver_in_app(%Tenant{} = tenant, %Delivery{channel: "in_app"} = delivery, payload) do
    Phoenix.PubSub.broadcast(Nerve.PubSub, topic(tenant), {:handoff_notification, payload})
    mark_delivered(tenant, delivery)
  end

  def mark_delivered(%Tenant{} = tenant, %Delivery{} = delivery) do
    Tenancy.with_tenant(tenant, fn ->
      delivery
      |> Delivery.changeset(%{
        status: "delivered",
        attempts: delivery.attempts + 1,
        delivered_at: DateTime.utc_now(),
        last_error: nil
      })
      |> Repo.update()
    end)
  end

  def mark_failed(%Tenant{} = tenant, %Delivery{} = delivery, error) do
    Tenancy.with_tenant(tenant, fn ->
      delivery
      |> Delivery.changeset(%{
        status: "failed",
        attempts: delivery.attempts + 1,
        last_error: inspect(error)
      })
      |> Repo.update()
    end)
  end

  defp enabled_channels(policy) do
    for channel <- ~w(in_app email), Map.get(policy || %{}, channel, true), do: channel
  end
end
