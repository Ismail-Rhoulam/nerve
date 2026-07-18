defmodule Nerve.Notifications do
  @moduledoc "Tenant-scoped in-app and retryable email notification delivery."
  use Boundary,
    deps: [Nerve, Nerve.Repo, Nerve.Tenancy, Nerve.Accounts],
    exports: [Delivery, DeliveryWorker]

  import Ecto.Query
  alias Nerve.{Accounts, Repo, Tenancy}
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
        kind: "handoff",
        payload: %{"handoff_case_id" => case_id},
        idempotency_key: "handoff:#{case_id}:#{recipient.id}",
        recipient_user_id: recipient.id,
        recipient_address: if(channel == "email", do: recipient.email),
        channel: channel
      })
      |> Repo.insert!()
    end)
  end

  def alert(%Tenant{} = tenant, kind, payload, idempotency_key)
      when is_binary(kind) and is_map(payload) and is_binary(idempotency_key) do
    result =
      Tenancy.with_tenant(tenant, fn ->
        tenant
        |> Accounts.list_users()
        |> Enum.flat_map(fn recipient ->
          Enum.map(~w(in_app email), fn channel ->
            attrs = %{
              tenant_id: tenant.id,
              recipient_user_id: recipient.id,
              recipient_address: if(channel == "email", do: recipient.email),
              channel: channel,
              kind: kind,
              payload: stringify(payload),
              idempotency_key: "#{idempotency_key}:#{recipient.id}"
            }

            %Delivery{}
            |> Delivery.changeset(attrs)
            |> Repo.insert(mode: :savepoint)
          end)
        end)
      end)

    deliveries =
      result
      |> Enum.flat_map(fn
        {:ok, delivery} -> [delivery]
        {:error, _changeset} -> []
      end)

    Enum.each(deliveries, fn
      %Delivery{channel: "in_app"} = delivery ->
        deliver_in_app(tenant, delivery, stringify(payload))

      %Delivery{channel: "email"} = delivery ->
        enqueue_email(tenant, delivery)
    end)

    {:ok, deliveries}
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
    event = if delivery.kind == "handoff", do: :handoff_notification, else: :safety_notification
    Phoenix.PubSub.broadcast(Nerve.PubSub, topic(tenant), {event, payload})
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

  def mark_escalated(%Tenant{} = tenant, %Delivery{} = delivery, error) do
    Tenancy.with_tenant(tenant, fn ->
      delivery
      |> Delivery.changeset(%{
        status: "escalated",
        attempts: delivery.attempts + 1,
        last_error: inspect(error),
        escalated_at: DateTime.utc_now()
      })
      |> Repo.update()
    end)
  end

  defp enabled_channels(policy) do
    for channel <- ~w(in_app email), Map.get(policy || %{}, channel, true), do: channel
  end

  defp stringify(map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)
end
