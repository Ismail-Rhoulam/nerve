defmodule Nerve.Handoffs do
  @moduledoc "Configurable reply-signal evaluation and atomic human handoff ownership."
  use Boundary,
    deps: [
      Nerve,
      Nerve.Repo,
      Nerve.Accounts,
      Nerve.Tenancy,
      Nerve.Conversations,
      Nerve.Notifications,
      Nerve.LLM,
      Nerve.Workflows
    ],
    exports: [Signal, Case]

  import Ecto.Query
  alias Nerve.{Repo, Tenancy, Accounts, Conversations, Notifications, LLM, Workflows}
  alias Nerve.Tenancy.Tenant
  alias Nerve.Conversations.{Conversation, Message}
  alias Nerve.Handoffs.{Signal, Case}

  def create_signal(%Tenant{} = tenant, attrs) do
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

  def update_signal(%Tenant{} = tenant, signal_id, attrs) do
    version_signal(tenant, signal_id, attrs, true)
  end

  def deactivate_signal(%Tenant{} = tenant, signal_id) do
    version_signal(tenant, signal_id, %{}, false)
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

  def get_signal!(%Tenant{} = tenant, id) do
    Tenancy.with_tenant(tenant, fn -> Repo.get!(Signal, id) end)
  end

  def evaluate_reply(%Tenant{} = tenant, body) when is_binary(body) do
    normalized = String.downcase(body)

    signals = list_active_signals(tenant)

    deterministic =
      Enum.find_value(signals, fn signal ->
        phrases = signal.examples ++ List.wrap(signal.conditions["phrases"])

        case Enum.find(phrases, &phrase_match?(normalized, &1)) do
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

        %{case: case_record, conversation: updated, deliveries: deliveries}
      end)

    with {:ok, handoff} <- result do
      Enum.each(handoff.deliveries, fn
        %Notifications.Delivery{channel: "in_app"} = delivery ->
          Notifications.deliver_in_app(tenant, delivery, %{
            handoff_case_id: handoff.case.id,
            conversation_id: conversation.id
          })

        %Notifications.Delivery{channel: "email"} = delivery ->
          Notifications.enqueue_email(tenant, delivery)
      end)

      {:ok, handoff}
    end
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

  def list_open(%Tenant{} = tenant, user_id) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from c in Case,
          where: c.assignee_user_id == ^user_id and c.status in ["open", "acknowledged"],
          order_by: [desc: c.inserted_at]
      )
    end)
  end

  defp phrase_match?(body, phrase) when is_binary(phrase) and phrase != "",
    do: String.contains?(body, String.downcase(phrase))

  defp phrase_match?(_body, _phrase), do: false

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

  defp version_signal(tenant, signal_id, attrs, active) do
    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)

      current =
        Repo.one!(from signal in Signal, where: signal.id == ^signal_id, lock: "FOR UPDATE")

      if not current.active, do: Repo.rollback(:signal_inactive)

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

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
