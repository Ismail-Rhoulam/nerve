defmodule Nerve.Outreach do
  @moduledoc """
  Draft storage + the human approval gate (.docs/02, .docs/05). A draft becomes
  `approved`/`dispatched` ONLY through `approve_draft/4`/`mark_dispatched/2` — the
  state machine in `Draft` refuses any other transition, and the boundary keeps the
  schema/Repo private so no other context can flip status. The context owns both the
  transition and the per-tenant PubSub broadcast the approval queue subscribes to.

  Also owns reply handling: any reply → human review; a buying-intent reply →
  immediate SQL handoff and the system stops touching the thread (.docs/04).
  """
  use Boundary,
    deps: [
      Nerve,
      Nerve.Repo,
      Nerve.Tenancy,
      Nerve.Prospects,
      Nerve.Events,
      Nerve.CRM,
      Nerve.Accounts
    ],
    exports: [Draft, HandoffCase, Notification]

  import Ecto.Query
  alias Nerve.{Repo, Tenancy, Events, Prospects, CRM}
  alias Nerve.Accounts.User
  alias Nerve.Tenancy.Tenant
  alias Nerve.Prospects.Prospect
  alias Nerve.Outreach.{Draft, HandoffCase, Notification}

  @buying_intent_terms ~w(price pricing cost budget demo trial call meeting calendar
    quote proposal timeline timing interested onboard contract buy purchase)
  @terminal_approval_statuses ~w(discarded frozen sql)

  @doc "PubSub topic for a tenant's approval queue (derived from session-trusted tenant id)."
  def topic(%Tenant{id: id}), do: "drafts:tenant:#{id}"
  def topic(tenant_id) when is_binary(tenant_id), do: "drafts:tenant:#{tenant_id}"

  @doc "Creates a pending draft and broadcasts it to the live approval queue."
  @spec create_draft(Tenant.t(), Prospect.t(), String.t(), String.t(), map()) ::
          {:ok, Draft.t()} | {:error, Ecto.Changeset.t()}
  def create_draft(%Tenant{} = tenant, %Prospect{} = prospect, kind, body, attrs \\ %{}) do
    result =
      Tenancy.with_tenant(tenant, fn ->
        attrs
        |> stringify()
        |> Map.merge(%{
          "tenant_id" => tenant.id,
          "prospect_id" => prospect.id,
          "kind" => kind,
          "body" => body
        })
        |> Draft.create_changeset()
        |> Repo.insert()
      end)

    with {:ok, draft} <- result do
      broadcast(tenant, {:draft_created, draft})

      if kind == "comment",
        do:
          Events.append(%{
            tenant: tenant,
            prospect_ref: prospect.prospect_ref,
            event_type: "comment_drafted",
            payload: %{"generated_by" => draft.generated_by}
          })

      {:ok, draft}
    end
  end

  @spec list_pending(Tenant.t()) :: [Draft.t()]
  def list_pending(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(from d in Draft, where: d.status == "pending", order_by: [desc: d.inserted_at])
    end)
  end

  @spec list_open_handoffs(Tenant.t()) :: [HandoffCase.t()]
  def list_open_handoffs(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from h in HandoffCase,
          where: h.status in ["open", "acknowledged"],
          order_by: [desc: h.opened_at]
      )
    end)
  end

  @spec list_notifications(Tenant.t(), User.t()) :: [Notification.t()]
  def list_notifications(%Tenant{} = tenant, %User{} = user) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from n in Notification,
          where: n.user_id == ^user.id,
          order_by: [desc: n.inserted_at]
      )
    end)
  end

  @spec resolve_handoff(Tenant.t(), Ecto.UUID.t(), User.t(), String.t()) ::
          {:ok, HandoffCase.t()} | {:error, term()}
  def resolve_handoff(%Tenant{} = tenant, handoff_id, %User{} = _user, resolution) do
    Tenancy.with_tenant(tenant, fn ->
      case Repo.get(HandoffCase, handoff_id) do
        nil ->
          {:error, :not_found}

        %HandoffCase{} = handoff ->
          handoff
          |> HandoffCase.resolve_changeset(%{
            status: "resolved",
            resolution: resolution,
            resolved_at: DateTime.utc_now()
          })
          |> Repo.update()
      end
    end)
  end

  @doc "Returns the newest pending draft for a prospect, if one exists."
  @spec pending_for_prospect(Tenant.t(), Prospect.t() | Ecto.UUID.t()) :: Draft.t() | nil
  def pending_for_prospect(%Tenant{} = tenant, %Prospect{id: prospect_id}) do
    pending_for_prospect(tenant, prospect_id)
  end

  def pending_for_prospect(%Tenant{} = tenant, prospect_id) when is_binary(prospect_id) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.one(
        from d in Draft,
          where: d.prospect_id == ^prospect_id and d.status == "pending",
          order_by: [desc: d.inserted_at],
          limit: 1
      )
    end)
  end

  @doc "Returns newest pending drafts keyed by prospect id for queue/detail summaries."
  @spec pending_for_prospects(Tenant.t(), [Ecto.UUID.t()]) :: %{Ecto.UUID.t() => Draft.t()}
  def pending_for_prospects(%Tenant{} = tenant, prospect_ids) when is_list(prospect_ids) do
    prospect_ids = Enum.uniq(prospect_ids)

    if prospect_ids == [] do
      %{}
    else
      Tenancy.with_tenant(tenant, fn ->
        Draft
        |> where([d], d.status == "pending" and d.prospect_id in ^prospect_ids)
        |> order_by([d], desc: d.inserted_at)
        |> Repo.all()
      end)
      |> Enum.reduce(%{}, fn draft, acc ->
        Map.put_new(acc, draft.prospect_id, draft)
      end)
    end
  end

  @doc "Pending approval queue rows enriched with the prospect context the operator needs."
  @spec list_pending_reviews(Tenant.t()) :: [
          %{id: Ecto.UUID.t(), draft: Draft.t(), prospect: Prospect.t()}
        ]
  def list_pending_reviews(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from d in Draft,
          join: p in Prospect,
          on: p.id == d.prospect_id,
          where: d.status == "pending",
          order_by: [desc: d.inserted_at],
          select: %{id: d.id, draft: d, prospect: p}
      )
    end)
  end

  @spec get_draft!(Tenant.t(), Ecto.UUID.t()) :: Draft.t()
  def get_draft!(%Tenant{} = tenant, id),
    do: Tenancy.with_tenant(tenant, fn -> Repo.get!(Draft, id) end)

  @spec get_review!(Tenant.t(), Ecto.UUID.t()) :: %{
          id: Ecto.UUID.t(),
          draft: Draft.t(),
          prospect: Prospect.t()
        }
  def get_review!(%Tenant{} = tenant, id) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.one!(
        from d in Draft,
          join: p in Prospect,
          on: p.id == d.prospect_id,
          where: d.id == ^id,
          select: %{id: d.id, draft: d, prospect: p}
      )
    end)
  end

  @doc """
  The human approval gate — the only path `pending → approved`. Body may be edited.
  Emits `comment_approved` for comment drafts; broadcasts removal so two approvers
  can't action the same draft.
  """
  @spec approve_draft(Tenant.t(), Ecto.UUID.t(), map(), Ecto.UUID.t()) ::
          {:ok, Draft.t()} | {:error, Ecto.Changeset.t()}
  def approve_draft(%Tenant{} = tenant, id, attrs, approver_id) do
    result =
      Tenancy.with_tenant(tenant, fn ->
        draft = Repo.get!(Draft, id)
        prospect = Repo.get!(Prospect, draft.prospect_id)

        if prospect.status in @terminal_approval_statuses do
          {:error, Draft.terminal_prospect_changeset(draft, prospect.status)}
        else
          draft
          |> Draft.approval_changeset(stringify(attrs), approver_id)
          |> Repo.update()
        end
      end)

    with {:ok, draft} <- result do
      broadcast(tenant, {:draft_resolved, draft})

      if draft.kind == "comment" do
        prospect = Prospects.get!(tenant, draft.prospect_id)

        Events.append(%{
          tenant: tenant,
          prospect_ref: prospect.prospect_ref,
          event_type: "comment_approved",
          payload: %{}
        })
      end

      {:ok, draft}
    end
  end

  @doc "Saves operator edits to a still-pending draft without approving it."
  @spec update_draft_body(Tenant.t(), Ecto.UUID.t(), map()) ::
          {:ok, Draft.t()} | {:error, Ecto.Changeset.t()}
  def update_draft_body(%Tenant{} = tenant, id, attrs) do
    result =
      Tenancy.with_tenant(tenant, fn ->
        Repo.get!(Draft, id)
        |> Draft.edit_changeset(stringify(attrs))
        |> Repo.update()
      end)

    with {:ok, draft} <- result do
      broadcast(tenant, {:draft_updated, draft})
      {:ok, draft}
    end
  end

  @spec reject_draft(Tenant.t(), Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, Draft.t()} | {:error, Ecto.Changeset.t()}
  def reject_draft(%Tenant{} = tenant, id, approver_id) do
    result =
      Tenancy.with_tenant(tenant, fn ->
        Repo.get!(Draft, id) |> Draft.reject_changeset(approver_id) |> Repo.update()
      end)

    with {:ok, draft} <- result do
      broadcast(tenant, {:draft_resolved, draft})
      {:ok, draft}
    end
  end

  @doc """
  Marks an approved draft as dispatched (posted/sent). In the pilot the operator
  does this after posting manually; in Arc 2 the BrowserOps worker calls it after
  a successful action. Emits `comment_posted` / `message_sent`.
  """
  @spec mark_dispatched(Tenant.t(), Draft.t()) :: {:ok, Draft.t()} | {:error, Ecto.Changeset.t()}
  def mark_dispatched(%Tenant{} = tenant, %Draft{} = draft) do
    result =
      Tenancy.with_tenant(tenant, fn ->
        draft |> Draft.dispatch_changeset() |> Repo.update()
      end)

    with {:ok, dispatched} <- result do
      prospect = Prospects.get!(tenant, draft.prospect_id)
      event_type = if draft.kind == "comment", do: "comment_posted", else: "message_sent"

      Events.append(%{
        tenant: tenant,
        prospect_ref: prospect.prospect_ref,
        event_type: event_type,
        payload: %{"direction" => "outbound"},
        variant_id: draft.variant_id
      })

      {:ok, dispatched}
    end
  end

  @doc """
  Records an inbound reply, classifies it, and routes it. Buying-intent → immediate
  SQL handoff: emit `sql_handoff`, set the prospect to `sql`, and the workflow stops
  touching the thread (.docs/04). Any reply also lands in the human review queue.
  """
  @spec record_reply(Tenant.t(), Prospect.t(), Draft.t() | nil, String.t()) ::
          {:ok, atom()} | {:error, term()}
  def record_reply(%Tenant{} = tenant, %Prospect{} = prospect, draft, reply_text) do
    classification = classify_reply(reply_text)
    reply_event = reply_event_type(draft)

    Events.append(%{
      tenant: tenant,
      prospect_ref: prospect.prospect_ref,
      event_type: reply_event,
      payload: %{},
      fit_score: prospect.fit_score,
      warmth_score: prospect.warmth_score
    })

    Events.append(%{
      tenant: tenant,
      prospect_ref: prospect.prospect_ref,
      event_type: "reply_classified",
      payload: %{"classification" => to_string(classification)}
    })

    if draft do
      Tenancy.with_tenant(tenant, fn ->
        draft |> Draft.reply_changeset(reply_text, to_string(classification)) |> Repo.update()
      end)
    end

    with :ok <- maybe_sql_handoff(tenant, prospect, draft, classification, reply_text) do
      {:ok, classification}
    end
  end

  @doc "Two messages, no reply → freeze 60 days and reset warmth to 0 (.docs/04)."
  @spec freeze(Tenant.t(), Prospect.t()) :: {:ok, Prospect.t()} | {:error, Ecto.Changeset.t()}
  def freeze(%Tenant{} = tenant, %Prospect{} = prospect) do
    {:ok, _} = Prospects.apply_scores(tenant, prospect, %{warmth_score: 0})
    Prospects.update_lifecycle(tenant, prospect, %{status: "frozen"})
  end

  @doc "Keyword buying-intent classifier (v0 — replaced by an LLM/model later)."
  @spec classify_reply(String.t()) :: :buying_intent | :positive | :neutral | :negative
  def classify_reply(text) when is_binary(text) do
    down = String.downcase(text)

    cond do
      Enum.any?(@buying_intent_terms, &String.contains?(down, &1)) -> :buying_intent
      Regex.match?(~r/\b(no|not interested|stop|unsubscribe|remove)\b/, down) -> :negative
      Regex.match?(~r/\b(thanks|great|sure|happy to|sounds good|yes)\b/, down) -> :positive
      true -> :neutral
    end
  end

  defp reply_event_type(%Draft{kind: "comment"}), do: "comment_received_reply"
  defp reply_event_type(_), do: "message_replied"

  defp maybe_sql_handoff(
         %Tenant{} = tenant,
         %Prospect{} = prospect,
         draft,
         :buying_intent,
         reply_text
       ) do
    case Prospects.mark_sql_handoff(tenant, prospect, %{
           "source" => "reply_classifier",
           "reason" => "buying_intent_reply"
         }) do
      {:ok, prospect} ->
        with {:ok, _handoff} <-
               open_handoff_case(tenant, prospect, draft, "buying_intent_reply", reply_text),
             :ok <- stop_workflow_for_handoff(tenant, prospect),
             {:ok, _job_or_skip} <- CRM.enqueue_sync(tenant, prospect) do
          :ok
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp maybe_sql_handoff(_tenant, _prospect, _draft, _classification, _reply_text), do: :ok

  defp open_handoff_case(%Tenant{} = tenant, %Prospect{} = prospect, draft, signal, reply_text) do
    assignee = pick_handoff_owner(tenant)
    now = DateTime.utc_now()

    result =
      Tenancy.with_tenant(tenant, fn ->
        HandoffCase.create_changeset(%{
          tenant_id: tenant.id,
          prospect_id: prospect.id,
          draft_id: draft && draft.id,
          owner_id: assignee && assignee.id,
          assignee_id: assignee && assignee.id,
          status: "open",
          signal: signal,
          classification: "buying_intent",
          reply_body: reply_text,
          opened_at: now
        })
        |> Repo.insert()
      end)

    with {:ok, handoff} <- result do
      maybe_notify_handoff_owner(tenant, handoff, assignee)
      broadcast(tenant, {:handoff_opened, handoff})
      {:ok, handoff}
    end
  end

  defp pick_handoff_owner(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.one(
        from u in User,
          where: u.role in ["admin", "operator", "reviewer"],
          order_by:
            fragment(
              "CASE ? WHEN 'admin' THEN 0 WHEN 'operator' THEN 1 WHEN 'reviewer' THEN 2 ELSE 9 END",
              u.role
            ),
          limit: 1
      )
    end)
  end

  defp maybe_notify_handoff_owner(_tenant, _handoff, nil), do: :ok

  defp maybe_notify_handoff_owner(%Tenant{} = tenant, %HandoffCase{} = handoff, %User{} = user) do
    Tenancy.with_tenant(tenant, fn ->
      Notification.create_changeset(%{
        tenant_id: tenant.id,
        user_id: user.id,
        handoff_case_id: handoff.id,
        kind: "handoff_opened",
        status: "unread",
        payload: %{
          "classification" => handoff.classification,
          "signal" => handoff.signal,
          "prospect_id" => handoff.prospect_id
        }
      })
      |> Repo.insert()
    end)

    :ok
  end

  defp stop_workflow_for_handoff(%Tenant{} = tenant, %Prospect{} = prospect) do
    now = DateTime.utc_now()

    Tenancy.with_tenant(tenant, fn ->
      from(s in "workflow_states",
        where: field(s, :prospect_id) == type(^prospect.id, Ecto.UUID)
      )
      |> Repo.update_all(
        set: [
          stage: "sql",
          paused: true,
          paused_reason: "sql_handoff",
          next_action_at: nil,
          pending_draft_id: nil,
          updated_at: now
        ]
      )

      query =
        from j in Oban.Job,
          where:
            j.worker == "Nerve.Workflows.ActionWorker" and
              j.state in ["scheduled", "available", "retryable", "suspended"] and
              fragment("?->>'prospect_id' = ?", j.args, type(^prospect.id, :string))

      {:ok, _count} = Oban.delete_all_jobs(query)
      :ok
    end)
  end

  defp broadcast(%Tenant{} = tenant, message) do
    Phoenix.PubSub.broadcast(Nerve.PubSub, topic(tenant), message)
  end

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
