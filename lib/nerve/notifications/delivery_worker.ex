defmodule Nerve.Notifications.DeliveryWorker do
  @moduledoc "Retries email delivery while preserving the tenant boundary."
  use Oban.Worker, queue: :outreach, max_attempts: 8, unique: [period: 86_400, fields: [:args]]

  alias Nerve.{Notifications, Tenancy}

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"tenant_id" => tenant_id, "delivery_id" => delivery_id},
        attempt: attempt,
        max_attempts: max_attempts
      }) do
    tenant = %Tenancy.Tenant{id: tenant_id}
    delivery = Notifications.get_delivery!(tenant, delivery_id)

    if delivery.status == "delivered" do
      :ok
    else
      adapter = Application.fetch_env!(:nerve, :notification_email_adapter)
      payload = Map.merge(delivery.payload || %{}, %{"kind" => delivery.kind})

      case adapter.deliver(delivery.recipient_address, payload) do
        :ok ->
          {:ok, _delivery} = Notifications.mark_delivered(tenant, delivery)
          :ok

        {:error, reason} ->
          if attempt >= max_attempts do
            {:ok, _delivery} = Notifications.mark_escalated(tenant, delivery, reason)
            Notifications.escalate_terminal_failure(tenant, delivery, reason)
          else
            {:ok, _delivery} = Notifications.mark_failed(tenant, delivery, reason)
          end

          {:error, reason}
      end
    end
  end
end
