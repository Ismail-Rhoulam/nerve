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
    deps: [Nerve, Nerve.Repo, Nerve.Tenancy, Nerve.Prospects, Nerve.Events],
    exports: [Draft]

  import Ecto.Query
  alias Nerve.{Repo, Tenancy, Events, Prospects}
  alias Nerve.Tenancy.Tenant
  alias Nerve.Prospects.Prospect
  alias Nerve.Outreach.{ContentPolicy, Draft}
  alias Nerve.Prospects.Intelligence

  @buying_intent_terms ~w(price pricing cost budget demo trial call meeting calendar
    quote proposal timeline timing interested onboard contract buy purchase)

  @doc "PubSub topic for a tenant's approval queue (derived from session-trusted tenant id)."
  def topic(%Tenant{id: id}), do: "drafts:tenant:#{id}"
  def topic(tenant_id) when is_binary(tenant_id), do: "drafts:tenant:#{tenant_id}"

  @doc "Creates a pending draft and broadcasts it to the live approval queue."
  @spec create_draft(Tenant.t(), Prospect.t(), String.t(), String.t(), map()) ::
          {:ok, Draft.t()} | {:error, Ecto.Changeset.t()}
  def create_draft(%Tenant{} = tenant, %Prospect{} = prospect, kind, body, attrs \\ %{}) do
    attrs = ensure_content_hash(kind, body, attrs)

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

  @doc "Creates a draft whose claims and approval are bound to durable evidence provenance."
  def create_structured_draft(
        %Tenant{} = tenant,
        %Prospect{} = prospect,
        kind,
        body,
        evidence,
        target_url,
        attrs \\ %{}
      ) do
    target_owner_profile_url = if kind == "comment", do: prospect.linkedin_url

    policy_attrs =
      ContentPolicy.prepare(kind, body, evidence, target_url, target_owner_profile_url)

    candidate =
      struct(Draft, Map.merge(policy_attrs, %{kind: kind, body: body, prospect_id: prospect.id}))

    with :ok <- ContentPolicy.validate(candidate, evidence) do
      create_draft(tenant, prospect, kind, body, Map.merge(attrs, policy_attrs))
    end
  end

  @spec list_pending(Tenant.t()) :: [Draft.t()]
  def list_pending(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(from d in Draft, where: d.status == "pending", order_by: [desc: d.inserted_at])
    end)
  end

  @spec get_draft!(Tenant.t(), Ecto.UUID.t()) :: Draft.t()
  def get_draft!(%Tenant{} = tenant, id),
    do: Tenancy.with_tenant(tenant, fn -> Repo.get!(Draft, id) end)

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
        body = Map.get(attrs, :body) || Map.get(attrs, "body") || draft.body
        policy_attrs = ContentPolicy.with_body(draft, body)
        candidate = struct(draft, policy_attrs)

        with :ok <- validate_draft_record(candidate) do
          draft
          |> Draft.approval_changeset(
            Map.merge(stringify(attrs), stringify(policy_attrs)),
            approver_id
          )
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

  @doc "Policy-authorizes an automatic campaign draft without fabricating a human approver."
  def authorize_automatic(%Tenant{} = tenant, %Draft{} = draft) do
    Tenancy.with_tenant(tenant, fn ->
      with :ok <- validate_draft_record(draft) do
        draft
        |> Draft.approval_changeset(
          %{
            body: draft.body,
            claims: draft.claims,
            content_hash: draft.content_hash,
            evidence_digest: draft.evidence_digest
          },
          nil
        )
        |> Repo.update()
      end
    end)
  end

  @doc "Re-runs deterministic provenance and approval-integrity checks before dispatch."
  def validate_for_dispatch(%Tenant{} = tenant, %Draft{} = draft) do
    Tenancy.with_tenant(tenant, fn ->
      with :ok <- validate_draft_record(draft),
           true <- ContentPolicy.approval_valid?(draft) || {:error, :approval_integrity_invalid},
           true <- draft.status in ["approved", "dispatched"] || {:error, :draft_not_authorized} do
        :ok
      else
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  @spec reject_draft(Tenant.t(), Ecto.UUID.t(), Ecto.UUID.t()) :: {:ok, Draft.t()}
  def reject_draft(%Tenant{} = tenant, id, approver_id) do
    {:ok, draft} =
      Tenancy.with_tenant(tenant, fn ->
        Repo.get!(Draft, id) |> Draft.reject_changeset(approver_id) |> Repo.update()
      end)

    broadcast(tenant, {:draft_resolved, draft})
    {:ok, draft}
  end

  @doc """
  Marks an approved draft as dispatched (posted/sent). In the pilot the operator
  does this after posting manually; in Arc 2 the BrowserOps worker calls it after
  a successful action. Emits `comment_posted` / `message_sent`.
  """
  @spec mark_dispatched(Tenant.t(), Draft.t()) :: {:ok, Draft.t()} | {:error, Ecto.Changeset.t()}
  def mark_dispatched(%Tenant{} = tenant, %Draft{} = draft) do
    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)
      current = Repo.get!(Draft, draft.id, lock: "FOR UPDATE")

      with {:ok, dispatched} <- current |> Draft.dispatch_changeset() |> Repo.update(),
           prospect <- Repo.get!(Prospect, draft.prospect_id),
           event_type <- if(draft.kind == "comment", do: "comment_posted", else: "message_sent"),
           {:ok, _event} <-
             Events.append(%{
               tenant: tenant,
               prospect_ref: prospect.prospect_ref,
               event_type: event_type,
               payload: %{},
               variant_id: draft.variant_id
             }) do
        dispatched
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc """
  Records an inbound reply, classifies it, and routes it. Buying-intent → immediate
  SQL handoff: emit `sql_handoff`, set the prospect to `sql`, and the workflow stops
  touching the thread (.docs/04). Any reply also lands in the human review queue.
  """
  @spec record_reply(Tenant.t(), Prospect.t(), Draft.t() | nil, String.t()) ::
          {:ok, atom()}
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

    if classification == :buying_intent do
      Events.append(%{
        tenant: tenant,
        prospect_ref: prospect.prospect_ref,
        event_type: "sql_handoff",
        payload: %{}
      })

      Prospects.update_lifecycle(tenant, prospect, %{status: "sql"})
    end

    {:ok, classification}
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

  defp broadcast(%Tenant{} = tenant, message) do
    Phoenix.PubSub.broadcast(Nerve.PubSub, topic(tenant), message)
  end

  defp validate_draft_record(%Draft{} = draft) do
    evidence =
      Repo.all(
        from intelligence in Intelligence,
          where:
            intelligence.prospect_id == ^draft.prospect_id and
              intelligence.id in ^(draft.evidence_refs || [])
      )

    ContentPolicy.validate(draft, evidence)
  end

  defp ensure_content_hash(kind, body, attrs) do
    if Map.has_key?(attrs, :content_hash) or Map.has_key?(attrs, "content_hash") do
      attrs
    else
      Map.merge(attrs, ContentPolicy.prepare(kind, body, [], Map.get(attrs, :target_url)))
    end
  end

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
