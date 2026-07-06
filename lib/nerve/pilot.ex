defmodule Nerve.Pilot do
  @moduledoc """
  Orchestrates the 14-day Wizard-of-Oz operator loop (.docs/07) over the REAL
  schema — no spreadsheets. Humans click; this context coordinates intake+scoring,
  inbound-event logging, the day's action queue, AI drafting, and the Day-14 funnel
  metrics. It performs zero automated LinkedIn actions; engagement stays human in
  the pilot.
  """
  use Boundary,
    deps: [
      Nerve,
      Nerve.Tenancy,
      Nerve.Prospects,
      Nerve.Scoring,
      Nerve.Events,
      Nerve.Outreach,
      Nerve.LLM
    ],
    exports: []

  alias Nerve.{Prospects, Scoring, Events, Outreach, LLM}
  alias Nerve.Tenancy.Tenant
  alias Nerve.Prospects.Prospect

  # Inbound reciprocal events the operator can log (the prospect acted on us).
  @inbound_events ~w(connection_accepted profile_view_received post_liked followed
    comment_received_reply message_replied)

  @doc "Imports a suspect and immediately Fit-scores it (Days 1–2 of the pilot)."
  @spec import_and_score(Tenant.t(), map()) :: {:ok, Prospect.t()} | {:error, term()}
  def import_and_score(%Tenant{} = tenant, attrs) do
    with {:ok, prospect} <- Prospects.import_suspect(tenant, attrs) do
      Scoring.score_fit(tenant, prospect)
    end
  end

  @doc "The inbound events an operator may log (catalog-validated)."
  def inbound_events, do: @inbound_events

  @doc """
  Logs an inbound (prospect→us) event, updates lifecycle, and recomputes Warmth so
  the prospect can cross threshold. Tagged `direction: inbound` so it earns warmth.
  """
  @spec log_inbound(Tenant.t(), Prospect.t(), String.t(), map()) ::
          {:ok, %{prospect: Prospect.t(), eligible: boolean()}} | {:error, term()}
  def log_inbound(%Tenant{} = tenant, %Prospect{} = prospect, event_type, payload \\ %{})
      when event_type in @inbound_events do
    {:ok, _event} =
      Events.append(%{
        tenant: tenant,
        prospect_ref: prospect.prospect_ref,
        event_type: event_type,
        payload: Map.merge(%{"direction" => "inbound"}, stringify(payload)),
        fit_score: prospect.fit_score,
        warmth_score: prospect.warmth_score
      })

    {:ok, prospect} = apply_inbound_lifecycle(tenant, prospect, event_type)

    case Scoring.score_warmth(tenant, prospect) do
      {:ok, %{prospect: updated, eligible: eligible}} ->
        {:ok, %{prospect: updated, eligible: eligible}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  The day's action queue (.docs/07 morning step): Fit-prioritized actionable
  prospects. The 30/day cap and 1-action/3–5-day cadence are surfaced by the UI;
  the operator executes manually in the pilot.
  """
  @spec action_queue(Tenant.t()) :: [map()]
  def action_queue(%Tenant{} = tenant) do
    Prospects.priority_queue(tenant, include_low_fit: false, include_terminal: false)
  end

  @doc "Prospects that have crossed BOTH thresholds → tomorrow's outreach queue."
  @spec outreach_queue(Tenant.t()) :: [Prospect.t()]
  def outreach_queue(%Tenant{} = tenant) do
    tenant
    |> Prospects.list(status: "warm")
    |> Enum.filter(&Scoring.outreach_eligible?/1)
  end

  @doc "Drafts a comment (post-only context) and queues it for approval."
  @spec draft_comment(Tenant.t(), Prospect.t(), String.t(), String.t()) ::
          {:ok, Nerve.Outreach.Draft.t()} | {:error, term()}
  def draft_comment(%Tenant{} = tenant, %Prospect{} = prospect, post_content, post_url \\ nil) do
    with {:ok, body} <- LLM.draft_comment(post_content) do
      Outreach.create_draft(tenant, prospect, "comment", body, %{
        context_ref: post_url,
        generated_by: "llm"
      })
    end
  end

  @doc "Drafts a personalized message (full dossier context) and queues it for approval."
  @spec draft_message(Tenant.t(), Prospect.t(), map()) ::
          {:ok, Nerve.Outreach.Draft.t()} | {:error, term()}
  def draft_message(%Tenant{} = tenant, %Prospect{} = prospect, dossier \\ %{}) do
    with {:ok, body} <- LLM.draft_message(build_dossier(prospect, dossier)) do
      Outreach.create_draft(tenant, prospect, "message", body, %{generated_by: "llm"})
    end
  end

  @doc """
  The Day-14 success-bar funnel, computed from the real event log (.docs/07).
  Returns counts for the metrics the pilot is judged on.
  """
  @spec funnel_metrics(Tenant.t(), DateTime.t()) :: map()
  def funnel_metrics(%Tenant{} = tenant, since) do
    count = &Events.count_since(tenant, &1, since)

    connections_sent = count.("connection_sent")
    connections_accepted = count.("connection_accepted")
    messages_sent = count.("message_sent")
    replies = count.("message_replied")

    %{
      suspects_imported: count.("suspect_imported"),
      connections_sent: connections_sent,
      connections_accepted: connections_accepted,
      connection_accept_rate: ratio(connections_accepted, connections_sent),
      warmth_threshold_crossings: count.("warmth_threshold_crossed"),
      messages_sent: messages_sent,
      replies: replies,
      reply_rate: ratio(replies, messages_sent),
      sqls: count.("sql_handoff"),
      account_warnings: count.("account_warning") + count.("account_restricted")
    }
  end

  defp apply_inbound_lifecycle(tenant, prospect, "connection_accepted") do
    Prospects.update_lifecycle(tenant, prospect, %{
      connected: true,
      status: "warm",
      last_event_at: DateTime.utc_now()
    })
  end

  defp apply_inbound_lifecycle(tenant, prospect, _event_type) do
    Prospects.update_lifecycle(tenant, prospect, %{last_event_at: DateTime.utc_now()})
  end

  defp build_dossier(%Prospect{} = prospect, extra) do
    %{
      first_name: prospect.full_name && List.first(String.split(prospect.full_name, " ")),
      company: prospect.company_name,
      title: prospect.title,
      fit_band: prospect.fit_band,
      warmth_score: prospect.warmth_score
    }
    |> Map.merge(extra)
  end

  defp ratio(_num, 0), do: 0.0
  defp ratio(num, denom), do: Float.round(num / denom, 3)

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
