defmodule Nerve.Operations do
  @moduledoc """
  Operator-facing pilot health aggregation.

  This context intentionally stays read-only. It gathers the durable signals that
  explain why the pilot can keep running, needs review, or is blocked.
  """
  use Boundary,
    deps: [
      Nerve,
      Nerve.Pilot,
      Nerve.Prospects,
      Nerve.Outreach,
      Nerve.Scheduler,
      Nerve.Workflows,
      Nerve.Tenancy
    ],
    exports: []

  alias Nerve.{Outreach, Pilot, Prospects, Scheduler, Workflows}
  alias Nerve.Tenancy.Tenant

  @doc "Builds the current operations snapshot for one workspace."
  @spec snapshot(Tenant.t()) :: map()
  def snapshot(%Tenant{} = tenant) do
    quota = Scheduler.quota_status(tenant.id)
    pending_reviews = Outreach.list_pending_reviews(tenant)
    action_entries = action_entries_with_workflows(tenant, pending_reviews)
    crm_queue = Prospects.crm_sync_queue(tenant)
    crm_activity = Prospects.crm_sync_activity(tenant, limit: 8)
    workflow_counts = workflow_counts(action_entries)
    blockers = blockers(quota, pending_reviews, action_entries, crm_queue)
    crm_counts = crm_counts(crm_queue)
    health = health(quota, pending_reviews, workflow_counts, crm_counts)

    %{
      health: health,
      health_label: health_label(health),
      quota: quota,
      pending_reviews: pending_reviews,
      pending_reviews_count: length(pending_reviews),
      action_queue: action_entries,
      action_queue_count: length(action_entries),
      workflow_counts: workflow_counts,
      blockers: blockers,
      blocker_count: length(blockers),
      crm_queue: crm_queue,
      crm_activity: crm_activity,
      crm_queue_count: length(crm_queue),
      crm_pending_count: crm_counts.pending,
      crm_failed_count: crm_counts.failed
    }
  end

  defp action_entries_with_workflows(%Tenant{} = tenant, pending_reviews) do
    pending_by_prospect =
      Map.new(pending_reviews, fn review -> {review.prospect.id, review.draft} end)

    tenant
    |> Pilot.action_queue()
    |> Enum.map(fn entry ->
      workflow = Workflows.workflow_summary(tenant, entry.prospect.id)

      entry
      |> Map.put(:workflow, workflow)
      |> Map.put(:pending_draft, Map.get(pending_by_prospect, entry.prospect.id))
    end)
  end

  defp workflow_counts(entries) do
    counts = Enum.frequencies_by(entries, & &1.workflow.status)

    %{
      not_started: Map.get(counts, :not_started, 0),
      running: Map.get(counts, :running, 0),
      paused: Map.get(counts, :paused, 0),
      done: Map.get(counts, :done, 0)
    }
  end

  defp blockers(quota, pending_reviews, action_entries, crm_queue) do
    []
    |> add_quota_blocker(quota)
    |> add_pending_review_blockers(pending_reviews)
    |> add_paused_workflow_blockers(action_entries)
    |> add_crm_failure_blockers(crm_queue)
    |> Enum.reverse()
  end

  defp add_quota_blocker(blockers, %{blocked_reason: nil}), do: blockers

  defp add_quota_blocker(blockers, quota) do
    [
      %{
        id: "quota-#{quota.blocked_reason}",
        kind: :quota,
        tone: :danger,
        title: "LinkedIn quota blocked",
        detail: quota.status_label,
        action_label: "Open integrations",
        path: "/integrations",
        prospect: nil
      }
      | blockers
    ]
  end

  defp add_pending_review_blockers(blockers, pending_reviews) do
    Enum.reduce(pending_reviews, blockers, fn review, acc ->
      [
        %{
          id: "approval-#{review.draft.id}",
          kind: :approval,
          tone: :warning,
          title: "Draft waiting for approval",
          detail:
            "#{String.capitalize(review.draft.kind)} draft must be reviewed before outreach continues.",
          action_label: "Review draft",
          path: "/approvals/#{review.draft.id}",
          prospect: review.prospect
        }
        | acc
      ]
    end)
  end

  defp add_paused_workflow_blockers(blockers, action_entries) do
    action_entries
    |> Enum.filter(&(&1.workflow.status == :paused))
    |> Enum.reject(& &1.pending_draft)
    |> Enum.reduce(blockers, fn entry, acc ->
      [
        %{
          id: "workflow-#{entry.prospect.id}",
          kind: :workflow,
          tone: :warning,
          title: "Workflow paused",
          detail: entry.workflow.label,
          action_label: "Open prospect",
          path: "/prospects/#{entry.prospect.id}",
          prospect: entry.prospect
        }
        | acc
      ]
    end)
  end

  defp add_crm_failure_blockers(blockers, crm_queue) do
    crm_queue
    |> Enum.filter(&(&1.crm_sync_status == "failed"))
    |> Enum.reduce(blockers, fn prospect, acc ->
      [
        %{
          id: "crm-#{prospect.id}",
          kind: :crm,
          tone: :danger,
          title: "CRM sync failed",
          detail: prospect.crm_sync_error || "Retry the CRM handoff.",
          action_label: "Open integrations",
          path: "/integrations",
          prospect: prospect
        }
        | acc
      ]
    end)
  end

  defp crm_counts(crm_queue) do
    %{
      pending: Enum.count(crm_queue, &(&1.crm_sync_status == "pending")),
      failed: Enum.count(crm_queue, &(&1.crm_sync_status == "failed"))
    }
  end

  defp health(%{blocked_reason: reason}, _reviews, _workflow_counts, _crm_counts)
       when not is_nil(reason),
       do: :blocked

  defp health(_quota, _reviews, _workflow_counts, %{failed: failed}) when failed > 0,
    do: :blocked

  defp health(%{status: :watch}, _reviews, _workflow_counts, _crm_counts), do: :watch

  defp health(_quota, reviews, _workflow_counts, _crm_counts) when reviews != [],
    do: :watch

  defp health(_quota, _reviews, %{paused: paused}, _crm_counts) when paused > 0,
    do: :watch

  defp health(_quota, _reviews, _workflow_counts, %{pending: pending}) when pending > 0,
    do: :watch

  defp health(_quota, _reviews, _workflow_counts, _crm_counts), do: :healthy

  defp health_label(:blocked), do: "Blocked"
  defp health_label(:watch), do: "Needs attention"
  defp health_label(:healthy), do: "Healthy"
end
