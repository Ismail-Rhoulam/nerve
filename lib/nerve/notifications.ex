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
      delivery =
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

      if channel == "email", do: insert_delivery_job!(tenant_id, delivery)
      delivery
    end)
  end

  def alert(%Tenant{} = tenant, kind, payload, idempotency_key, opts \\ [])
      when is_binary(kind) and is_map(payload) and is_binary(idempotency_key) do
    with {:ok, deliveries} <-
           persist_alert(tenant, kind, payload, idempotency_key, ~w(in_app email), opts) do
      Enum.each(deliveries, fn
        %Delivery{channel: "in_app"} = delivery ->
          deliver_in_app(tenant, delivery, stringify(payload))

        %Delivery{channel: "email"} ->
          :ok
      end)

      {:ok, deliveries}
    end
  end

  def escalate_terminal_failure(%Tenant{} = tenant, %Delivery{} = failed, reason) do
    :telemetry.execute(
      [:nerve, :notification, :terminal_failure],
      %{count: 1},
      %{delivery_id: failed.id, kind: failed.kind, reason: inspect(reason)}
    )

    payload = %{
      "failed_delivery_id" => failed.id,
      "kind" => failed.kind,
      "reason" => inspect(reason)
    }

    with {:ok, deliveries} <-
           persist_alert(
             tenant,
             "notification_delivery_exhausted",
             payload,
             "notification-exhausted:#{failed.id}",
             ["in_app"],
             []
           ) do
      Enum.each(deliveries, &deliver_in_app(tenant, &1, payload))
      {:ok, deliveries}
    end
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

  defp persist_alert(tenant, kind, payload, idempotency_key, channels, opts) do
    insert_delivery =
      Keyword.get(opts, :insert_delivery, fn changeset ->
        Repo.insert(changeset, mode: :savepoint)
      end)

    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)

      recipients = Repo.all(Accounts.User)

      Enum.flat_map(recipients, fn recipient ->
        Enum.flat_map(channels, fn channel ->
          attrs = %{
            tenant_id: tenant.id,
            recipient_user_id: recipient.id,
            recipient_address: if(channel == "email", do: recipient.email),
            channel: channel,
            kind: kind,
            payload: stringify(payload),
            idempotency_key: "#{idempotency_key}:#{recipient.id}"
          }

          case %Delivery{} |> Delivery.changeset(attrs) |> insert_delivery.() do
            {:ok, delivery} ->
              if channel == "email", do: insert_delivery_job!(tenant.id, delivery)
              [delivery]

            {:error, changeset} ->
              if match?(%Ecto.Changeset{}, changeset) and unique_conflict?(changeset) do
                []
              else
                :telemetry.execute(
                  [:nerve, :notification, :persistence_failure],
                  %{count: 1},
                  %{kind: kind, channel: channel}
                )

                Repo.rollback({:notification_persistence_failed, changeset})
              end
          end
        end)
      end)
    end)
  end

  defp insert_delivery_job!(tenant_id, delivery) do
    case %{tenant_id: tenant_id, delivery_id: delivery.id}
         |> Nerve.Notifications.DeliveryWorker.new()
         |> Oban.insert() do
      {:ok, _job} -> :ok
      {:error, reason} -> Repo.rollback({:notification_outbox_failed, reason})
    end
  end

  defp unique_conflict?(changeset) do
    Enum.any?(changeset.errors, fn {_field, {_message, opts}} ->
      opts[:constraint] == :unique
    end)
  end

  defp stringify(map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)
end
