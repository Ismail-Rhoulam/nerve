defmodule Nerve.Handoffs do
  @moduledoc "Configurable reply-signal evaluation and atomic human handoff ownership."
  use Boundary,
    deps: [
      Nerve,
      Nerve.Repo,
      Nerve.Accounts,
      Nerve.Tenancy,
      Nerve.Conversations,
      Nerve.Prospects,
      Nerve.Notifications,
      Nerve.LLM,
      Nerve.Workflows
    ],
    exports: [Signal, Case, AssignmentHistory]

  import Ecto.Query
  alias Nerve.{Repo, Tenancy, Accounts, Conversations, Notifications, LLM, Prospects, Workflows}
  alias Nerve.Tenancy.Tenant
  alias Nerve.Conversations.{Conversation, Message}
  alias Nerve.Handoffs.{AssignmentHistory, Case, Signal}
  alias Nerve.Accounts.User

  def create_signal(%Tenant{} = tenant, %User{} = actor, attrs) do
    with :ok <- authorize_signal_admin(tenant, actor) do
      Tenancy.with_tenant(tenant, fn ->
        %Signal{}
        |> Signal.changeset(
          attrs
          |> stringify()
          |> Map.put("tenant_id", tenant.id)
          |> Map.put_new("signal_key", Ecto.UUID.generate())
        )
        |> Repo.insert()
      end)
    end
  end

  def update_signal(%Tenant{} = tenant, %User{} = actor, signal_id, attrs) do
    with :ok <- authorize_signal_admin(tenant, actor) do
      version_signal(tenant, signal_id, attrs, true)
    end
  end

  def deactivate_signal(%Tenant{} = tenant, %User{} = actor, signal_id) do
    with :ok <- authorize_signal_admin(tenant, actor) do
      version_signal(tenant, signal_id, %{}, false, :active_required)
    end
  end

  def reactivate_signal(%Tenant{} = tenant, %User{} = actor, signal_id) do
    with :ok <- authorize_signal_admin(tenant, actor) do
      version_signal(tenant, signal_id, %{}, true, :inactive_required)
    end
  end

  def list_signal_versions(%Tenant{} = tenant, signal_key) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from signal in Signal,
          where: signal.signal_key == ^signal_key,
          order_by: [desc: signal.version]
      )
    end)
  end

  def list_active_signals(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(from s in Signal, where: s.active, order_by: [asc: s.name, desc: s.version])
    end)
  end

  def list_signal_heads(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from signal in Signal,
          distinct: signal.signal_key,
          order_by: [asc: signal.signal_key, desc: signal.version]
      )
    end)
  end

  def get_signal!(%Tenant{} = tenant, id) do
    Tenancy.with_tenant(tenant, fn -> Repo.get!(Signal, id) end)
  end

  def evaluate_reply(%Tenant{} = tenant, body) when is_binary(body) do
    normalized = String.downcase(body)

    signals = list_active_signals(tenant)

    deterministic =
      Enum.find_value(signals, fn signal ->
        phrases = signal.examples ++ List.wrap(signal.conditions["phrases"])
        intents = List.wrap(signal.conditions["intents"])
        categories = List.wrap(signal.conditions["categories"])

        case Enum.find(phrases, &phrase_match?(normalized, &1)) ||
               Enum.find(intents, &intent_match?(normalized, &1)) ||
               Enum.find(categories, &category_match?(normalized, &1)) do
          nil ->
            nil

          phrase ->
            {:match, signal, %{confidence: 1.0, evidence: "matched configured phrase: #{phrase}"}}
        end
      end)

    deterministic || semantic_match(body, signals)
  end

  def trigger(
        %Tenant{} = tenant,
        %Conversation{} = conversation,
        %Message{} = message,
        %Signal{} = signal,
        decision
      ) do
    case existing_handoff(tenant, message.id) do
      nil -> create_handoff_once(tenant, conversation, message, signal, decision)
      existing -> {:ok, existing_handoff_result(tenant, existing)}
    end
  end

  defp create_handoff_once(
         %Tenant{} = tenant,
         %Conversation{} = conversation,
         %Message{} = message,
         %Signal{} = signal,
         decision
       ) do
    result =
      Repo.transaction(fn ->
        Repo.set_tenant!(tenant.id)

        locked =
          Repo.one!(from c in Conversation, where: c.id == ^conversation.id, lock: "FOR UPDATE")

        if locked.owner_type != "automation" or locked.status != "active" do
          Repo.rollback(:conversation_not_automated)
        end

        case_record =
          %Case{}
          |> Case.create_changeset(%{
            tenant_id: tenant.id,
            conversation_id: locked.id,
            handoff_signal_id: signal.id,
            signal_version: signal.version,
            matched_message_id: message.id,
            evidence: decision.evidence,
            confidence: decision.confidence,
            assignee_user_id: signal.assignee_user_id
          })
          |> Repo.insert()
          |> case do
            {:ok, record} -> record
            # The FOR UPDATE lock + owner check above already serialize this, so the
            # one_open_handoff_per_conversation index is a backstop — surface it as a
            # clean rollback, never a raise that aborts the whole inbox-sync batch.
            {:error, changeset} -> Repo.rollback({:handoff_case_invalid, changeset})
          end

        updated = Conversations.transfer_to_human!(locked, signal.assignee_user_id)
        Workflows.stop_for_handoff!(tenant, locked.prospect_id)

        recipient = Accounts.get_user!(tenant, signal.assignee_user_id)

        deliveries =
          Notifications.create_deliveries!(
            tenant.id,
            case_record.id,
            recipient,
            signal.notification_policy
          )

        %{case: case_record, conversation: updated, deliveries: deliveries, new?: true}
      end)

    with {:ok, handoff} <- result do
      Enum.each(handoff.deliveries, fn
        %Notifications.Delivery{channel: "in_app"} = delivery ->
          Notifications.deliver_in_app(tenant, delivery, %{
            handoff_case_id: handoff.case.id,
            conversation_id: conversation.id
          })

        %Notifications.Delivery{channel: "email"} ->
          # The durable Oban job is inserted in the same transaction as delivery.
          :ok
      end)

      {:ok, handoff}
    else
      {:error, reason} -> recover_concurrent_handoff(tenant, message.id, reason)
    end
  end

  defp recover_concurrent_handoff(tenant, message_id, reason) do
    case existing_handoff(tenant, message_id) do
      nil -> {:error, reason}
      existing -> {:ok, existing_handoff_result(tenant, existing)}
    end
  end

  defp existing_handoff(tenant, message_id) do
    Tenancy.with_tenant(tenant, fn -> Repo.get_by(Case, matched_message_id: message_id) end)
  end

  defp existing_handoff_result(tenant, existing) do
    Tenancy.with_tenant(tenant, fn ->
      %{
        case: existing,
        conversation: Repo.get!(Conversation, existing.conversation_id),
        deliveries:
          Repo.all(
            from delivery in Notifications.Delivery,
              where: delivery.handoff_case_id == ^existing.id
          ),
        new?: false
      }
    end)
  end

  def acknowledge(%Tenant{} = tenant, case_id, user_id) do
    Tenancy.with_tenant(tenant, fn ->
      case_record = Repo.get!(Case, case_id)

      cond do
        case_record.assignee_user_id != user_id -> {:error, :not_assignee}
        case_record.status != "open" -> {:error, :not_open}
        true -> case_record |> Case.acknowledge_changeset() |> Repo.update()
      end
    end)
  end

  def resolve(%Tenant{} = tenant, case_id, user_id, resolution) do
    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)
      case_record = Repo.get!(Case, case_id, lock: "FOR UPDATE")

      if case_record.assignee_user_id != user_id, do: Repo.rollback(:not_assignee)
      # Guard the state machine: a case that is already resolved must not be
      # re-resolved — a stray "resume" would re-arm automation on a conversation a
      # human explicitly closed.
      unless case_record.status in ["open", "acknowledged"], do: Repo.rollback(:already_resolved)

      conversation = Repo.get!(Conversation, case_record.conversation_id)
      resolved = case_record |> Case.resolve_changeset(resolution) |> Repo.update!()
      updated = Conversations.resolve!(conversation, resolution)
      Workflows.resolve_handoff!(tenant, conversation.prospect_id, resolution)
      %{case: resolved, conversation: updated}
    end)
  end

  def list_open(%Tenant{} = tenant, user_id) when is_binary(user_id) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from c in Case,
          where: c.assignee_user_id == ^user_id and c.status in ["open", "acknowledged"],
          order_by: [desc: c.inserted_at]
      )
    end)
  end

  def list_open(%Tenant{} = tenant, %User{} = user) do
    Tenancy.with_tenant(tenant, fn ->
      query =
        from case_record in Case,
          where: case_record.status in ["open", "acknowledged"],
          order_by: [asc: case_record.inserted_at]

      query =
        if user.role == "admin",
          do: query,
          else: where(query, [record], record.assignee_user_id == ^user.id)

      Repo.all(query)
    end)
  end

  def reassign(%Tenant{} = tenant, case_id, %User{} = actor, new_assignee_id, reason) do
    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)

      if actor.tenant_id != tenant.id, do: Repo.rollback(:tenant_mismatch)

      case_record = Repo.get!(Case, case_id, lock: "FOR UPDATE")
      new_assignee = Repo.get(User, new_assignee_id) || Repo.rollback(:assignee_not_found)

      unless actor.role == "admin" or case_record.assignee_user_id == actor.id,
        do: Repo.rollback(:not_authorized)

      unless case_record.status in ["open", "acknowledged"],
        do: Repo.rollback(:case_not_open)

      updated = case_record |> Case.reassign_changeset(new_assignee.id) |> Repo.update!()
      conversation = Repo.get!(Conversation, case_record.conversation_id)
      Conversations.reassign_human!(conversation, new_assignee.id)

      %AssignmentHistory{}
      |> AssignmentHistory.changeset(%{
        tenant_id: tenant.id,
        handoff_case_id: case_record.id,
        from_user_id: case_record.assignee_user_id,
        to_user_id: new_assignee.id,
        changed_by_user_id: actor.id,
        reason: reason
      })
      |> Repo.insert!()

      updated
    end)
  end

  def case_context(%Tenant{} = tenant, %Case{} = case_record) do
    Tenancy.with_tenant(tenant, fn ->
      conversation = Repo.get!(Conversation, case_record.conversation_id)
      prospect = Prospects.get!(tenant, conversation.prospect_id)

      %{
        conversation: conversation,
        messages: Conversations.list_messages(tenant, conversation.id),
        intelligence: Prospects.list_intelligence(tenant, prospect),
        assignment_history:
          Repo.all(
            from history in AssignmentHistory,
              where: history.handoff_case_id == ^case_record.id,
              order_by: [asc: history.inserted_at]
          ),
        notifications:
          Repo.all(
            from delivery in Notifications.Delivery,
              where: delivery.handoff_case_id == ^case_record.id,
              order_by: [asc: delivery.inserted_at]
          ),
        age_minutes: max(0, DateTime.diff(DateTime.utc_now(), case_record.inserted_at, :minute)),
        escalated?:
          Repo.exists?(
            from delivery in Notifications.Delivery,
              where:
                delivery.handoff_case_id == ^case_record.id and
                  delivery.status == "escalated"
          )
      }
    end)
  end

  defp phrase_match?(body, phrase) when is_binary(phrase) and phrase != "",
    do: String.contains?(body, String.downcase(phrase))

  defp phrase_match?(_body, _phrase), do: false

  defp intent_match?(body, "meeting_request"),
    do: Regex.match?(~r/\b(meeting|calendar|schedule|call)\b/u, body)

  defp intent_match?(body, "pricing_request"),
    do: Regex.match?(~r/\b(price|pricing|cost|budget|quote)\b/u, body)

  defp intent_match?(body, "technical_question"),
    do: Regex.match?(~r/\b(api|integration|security|architecture|technical)\b/u, body)

  defp intent_match?(_body, _intent), do: false

  defp category_match?(body, "buying_intent"),
    do: Regex.match?(~r/\b(price|pricing|cost|budget|quote|demo|meeting|calendar|buy)\b/u, body)

  defp category_match?(body, "negative"),
    do: Regex.match?(~r/\b(no|not interested|stop|unsubscribe|remove)\b/u, body)

  defp category_match?(body, "positive"),
    do: Regex.match?(~r/\b(thanks|great|yes|sounds good|interested)\b/u, body)

  defp category_match?(_body, _category), do: false

  defp semantic_match(_body, []), do: :no_match

  defp semantic_match(body, signals) do
    public_signals =
      Enum.map(
        signals,
        &%{id: &1.id, name: &1.name, description: &1.description, examples: &1.examples}
      )

    with {:ok, %{"matched_signal_id" => id, "confidence" => confidence} = result}
         when is_binary(id) <-
           LLM.classify_handoff(body, public_signals),
         %Signal{} = signal <- Enum.find(signals, &(&1.id == id)),
         true <- is_number(confidence) and confidence >= signal.confidence_threshold do
      {:match, signal,
       %{confidence: confidence, evidence: result["evidence"] || "semantic signal match"}}
    else
      _ -> :no_match
    end
  end

  defp version_signal(tenant, signal_id, attrs, active),
    do: version_signal(tenant, signal_id, attrs, active, :active_required)

  defp version_signal(tenant, signal_id, attrs, active, required_state) do
    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)

      current =
        Repo.one!(from signal in Signal, where: signal.id == ^signal_id, lock: "FOR UPDATE")

      case {required_state, current.active} do
        {:active_required, false} -> Repo.rollback(:signal_inactive)
        {:inactive_required, true} -> Repo.rollback(:signal_already_active)
        _ -> :ok
      end

      current
      |> Ecto.Changeset.change(active: false)
      |> Repo.update!()

      version_attrs =
        current
        |> Map.from_struct()
        |> Map.take([
          :name,
          :description,
          :examples,
          :conditions,
          :confidence_threshold,
          :severity,
          :assignee_user_id,
          :notification_policy
        ])
        |> Map.merge(attrs |> stringify() |> atomize_signal_attrs())
        |> Map.merge(%{
          tenant_id: tenant.id,
          signal_key: current.signal_key,
          supersedes_id: current.id,
          version: current.version + 1,
          active: active
        })

      %Signal{}
      |> Signal.changeset(version_attrs)
      |> Repo.insert()
      |> case do
        {:ok, version} -> version
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
    |> case do
      {:ok, version} -> {:ok, version}
      {:error, reason} -> {:error, reason}
    end
  end

  defp atomize_signal_attrs(attrs) do
    allowed =
      ~w(name description examples conditions confidence_threshold severity assignee_user_id notification_policy)a

    Map.new(attrs, fn {key, value} ->
      atom_key = if is_atom(key), do: key, else: String.to_existing_atom(key)
      {atom_key, value}
    end)
    |> Map.take(allowed)
  end

  defp authorize_signal_admin(%Tenant{id: tenant_id}, %User{tenant_id: tenant_id, role: "admin"}),
    do: :ok

  defp authorize_signal_admin(%Tenant{id: tenant_id}, %User{tenant_id: user_tenant_id})
       when tenant_id != user_tenant_id,
       do: {:error, :tenant_mismatch}

  defp authorize_signal_admin(_tenant, _actor), do: {:error, :not_authorized}

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
