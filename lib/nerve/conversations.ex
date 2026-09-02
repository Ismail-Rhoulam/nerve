defmodule Nerve.Conversations do
  @moduledoc "Conversation persistence, message history, and explicit ownership changes."
  use Boundary, deps: [Nerve, Nerve.Repo, Nerve.Tenancy], exports: [Conversation, Message]

  import Ecto.Query
  alias Nerve.{Repo, Tenancy}
  alias Nerve.Tenancy.Tenant
  alias Nerve.Conversations.{Conversation, Message}

  def get_or_create(%Tenant{} = tenant, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      prospect_id = value(attrs, :prospect_id)
      campaign_id = value(attrs, :campaign_id)

      # campaign_id is optional; Ecto forbids `== nil` in a query, so branch on is_nil.
      query =
        if is_nil(campaign_id) do
          from c in Conversation,
            where: c.prospect_id == ^prospect_id and is_nil(c.campaign_id)
        else
          from c in Conversation,
            where: c.prospect_id == ^prospect_id and c.campaign_id == ^campaign_id
        end

      case Repo.one(query) do
        nil ->
          %Conversation{}
          |> Conversation.changeset(Map.put(stringify(attrs), "tenant_id", tenant.id))
          |> Repo.insert()

        conversation ->
          {:ok, conversation}
      end
    end)
  end

  def get!(%Tenant{} = tenant, id),
    do: Tenancy.with_tenant(tenant, fn -> Repo.get!(Conversation, id) end)

  def list_messages(%Tenant{} = tenant, conversation_id) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from m in Message,
          where: m.conversation_id == ^conversation_id,
          order_by: [asc: m.occurred_at]
      )
    end)
  end

  def get_message_by_dedup(%Tenant{} = tenant, dedup_key) do
    Tenancy.with_tenant(tenant, fn -> Repo.get_by(Message, dedup_key: dedup_key) end)
  end

  def advance_message_processing(%Tenant{} = tenant, message_id, state, attrs \\ %{}) do
    Tenancy.with_tenant(tenant, fn ->
      message = Repo.get!(Message, message_id, lock: "FOR UPDATE")

      if processing_rank(message.processing_state) >= processing_rank(state) do
        {:ok, message}
      else
        message
        |> Message.processing_changeset(
          attrs
          |> Map.put(:processing_state, state)
          |> Map.put(:processing_error, nil)
          |> then(fn values ->
            if state == "completed",
              do: Map.put(values, :processed_at, DateTime.utc_now()),
              else: values
          end)
        )
        |> Repo.update()
      end
    end)
  end

  def start_message_processing(%Tenant{} = tenant, message_id) do
    Tenancy.with_tenant(tenant, fn ->
      message = Repo.get!(Message, message_id, lock: "FOR UPDATE")

      message
      |> Message.processing_changeset(%{
        processing_attempts: message.processing_attempts + 1,
        processing_error: nil
      })
      |> Repo.update()
    end)
  end

  def mark_message_processing_error(%Tenant{} = tenant, message_id, reason) do
    Tenancy.with_tenant(tenant, fn ->
      message = Repo.get!(Message, message_id, lock: "FOR UPDATE")

      message
      |> Message.processing_changeset(%{processing_error: inspect(reason)})
      |> Repo.update()
    end)
  end

  def record_message(%Tenant{} = tenant, %Conversation{} = conversation, attrs) do
    now = value(attrs, :occurred_at) || DateTime.utc_now()
    direction = to_string(value(attrs, :direction))

    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)

      message_attrs =
        attrs
        |> stringify()
        |> Map.merge(%{
          "tenant_id" => tenant.id,
          "conversation_id" => conversation.id,
          "occurred_at" => now,
          "direction" => direction
        })

      with {:ok, message} <- %Message{} |> Message.changeset(message_attrs) |> Repo.insert(),
           {:ok, updated} <-
             conversation
             |> Conversation.changeset(timestamp_attr(direction, now))
             |> Repo.update() do
        %{message: message, conversation: updated}
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def transfer_to_human!(%Conversation{} = conversation, user_id) do
    conversation
    |> Conversation.changeset(%{
      owner_type: "human",
      owner_user_id: user_id,
      status: "handed_off"
    })
    |> Repo.update!()
  end

  def reassign_human!(%Conversation{} = conversation, user_id) do
    conversation
    |> Conversation.changeset(%{owner_type: "human", owner_user_id: user_id})
    |> Repo.update!()
  end

  def resolve!(%Conversation{} = conversation, resolution)
      when resolution in ~w(resume freeze complete) do
    attrs =
      case resolution do
        "resume" -> %{owner_type: "automation", owner_user_id: nil, status: "active"}
        "freeze" -> %{status: "frozen"}
        "complete" -> %{status: "completed"}
      end

    conversation |> Conversation.changeset(attrs) |> Repo.update!()
  end

  defp timestamp_attr("inbound", now), do: %{last_inbound_at: now}
  defp timestamp_attr("outbound", now), do: %{last_outbound_at: now}
  defp processing_rank("stored"), do: 0
  defp processing_rank("automation_halted"), do: 1
  defp processing_rank("reply_event_recorded"), do: 2
  defp processing_rank("warmth_scored"), do: 3
  defp processing_rank("effects_applied"), do: 4
  defp processing_rank("completed"), do: 5
  defp value(map, key), do: Map.get(map, key) || Map.get(map, to_string(key))
  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
