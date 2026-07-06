defmodule NerveWeb.ApprovalQueueLive do
  @moduledoc """
  The real-time human approval queue (.docs/02, .docs/05). Drafts stream in as the
  LLM/workers produce them (per-tenant PubSub); a human approves/edits/rejects and
  the row disappears for every connected approver. The LiveView NEVER flips status
  itself - `Nerve.Outreach.approve_draft/4` owns the transition and the broadcast.
  """
  use NerveWeb, :live_view

  alias Nerve.{Outreach, Workflows}

  @impl true
  def mount(_params, _session, socket) do
    tenant = socket.assigns.current_tenant
    if connected?(socket), do: Phoenix.PubSub.subscribe(Nerve.PubSub, Outreach.topic(tenant))

    reviews = Outreach.list_pending_reviews(tenant)

    {:ok,
     socket
     |> assign(page_title: "Approvals", pending_count: length(reviews))
     |> stream(:drafts, reviews)}
  end

  @impl true
  def handle_info({:draft_created, draft}, socket) do
    review = Outreach.get_review!(socket.assigns.current_tenant, draft.id)

    {:noreply,
     socket
     |> update(:pending_count, &(&1 + 1))
     |> stream_insert(:drafts, review, at: 0)}
  end

  def handle_info({:draft_resolved, draft}, socket) do
    {:noreply,
     socket
     |> update(:pending_count, &max(&1 - 1, 0))
     |> stream_delete(:drafts, %{id: draft.id})}
  end

  @impl true
  def handle_event("approve", %{"draft_id" => id, "body" => body}, socket) do
    %{current_tenant: tenant, current_user: user} = socket.assigns

    case Outreach.approve_draft(tenant, id, %{"body" => body}, user.id) do
      {:ok, draft} ->
        Workflows.resume_after_approval(tenant, draft.prospect_id, draft)

        {:noreply,
         socket
         |> update(:pending_count, &max(&1 - 1, 0))
         |> put_flash(:info, approval_flash(draft))
         |> stream_delete(:drafts, %{id: draft.id})}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Could not approve this draft.")}
    end
  end

  def handle_event("reject", %{"id" => id}, socket) do
    %{current_tenant: tenant, current_user: user} = socket.assigns

    case Outreach.reject_draft(tenant, id, user.id) do
      {:ok, draft} ->
        {:noreply,
         socket
         |> update(:pending_count, &max(&1 - 1, 0))
         |> put_flash(:info, "Draft rejected.")
         |> stream_delete(:drafts, %{id: draft.id})}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Could not reject this draft.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Approval queue
      <:subtitle>{@pending_count} pending</:subtitle>
    </.header>

    <section class="nerve-panel mb-5 flex flex-col gap-3 p-4 sm:flex-row sm:items-center sm:justify-between">
      <div class="flex items-center gap-3">
        <span class="flex size-10 items-center justify-center rounded-lg bg-blue-50 text-blue-700">
          <.icon name="hero-inbox-stack" class="size-5" />
        </span>

        <div>
          <p class="font-semibold text-zinc-950">{@pending_count} pending reviews</p>

          <p class="text-sm text-zinc-600">Messages and comments stay human-approved.</p>
        </div>
      </div>

      <span class="inline-flex w-fit rounded-md bg-emerald-50 px-2 py-1 text-xs font-semibold text-emerald-700 ring-1 ring-emerald-200">
        Human gate active
      </span>
    </section>

    <div id="approvals" phx-update="stream" class="mt-4 space-y-4 has-[*]:[&_#queue-empty]:hidden">
      <div :for={{dom_id, review} <- @streams.drafts} id={dom_id}>
        <.draft_card review={review} />
      </div>

      <div
        id="queue-empty"
        class="hidden only:block rounded-lg border border-dashed border-zinc-300 bg-white p-8 text-center text-zinc-500"
      >
        No drafts awaiting approval.
      </div>
    </div>
    """
  end

  attr :review, :map, required: true

  defp draft_card(assigns) do
    assigns =
      assigns
      |> assign(:draft, assigns.review.draft)
      |> assign(:prospect, assigns.review.prospect)

    ~H"""
    <div class="nerve-panel p-4">
      <div class="flex flex-col gap-3 lg:flex-row lg:items-start lg:justify-between">
        <div class="min-w-0">
          <div class="flex flex-wrap items-center gap-2">
            <span class="rounded-md bg-zinc-100 px-2 py-1 text-xs font-semibold uppercase text-zinc-600 ring-1 ring-zinc-200">
              {@draft.kind}
            </span>
            <span class="text-xs text-zinc-400">{@draft.generated_by}</span>
            <span class="text-xs text-zinc-400">{format_time(@draft.inserted_at)}</span>
          </div>

          <div class="mt-2">
            <.link
              navigate={~p"/prospects/#{@prospect.id}"}
              class="font-semibold text-zinc-900 hover:text-zinc-600"
            >
              {@prospect.full_name || "Prospect"}
            </.link>

            <p class="mt-0.5 break-words text-sm text-zinc-500">
              {@prospect.title || "Role unknown"} - {@prospect.company_name || "Company unknown"}
            </p>
          </div>
        </div>

        <div class="grid grid-cols-3 gap-2 text-right text-xs">
          <.score label="Fit" value={@prospect.fit_score || "-"} tone={@prospect.fit_band} />
          <.score label="Warmth" value={@prospect.warmth_score || 0} tone="warmth" />
          <.score label="Status" value={@prospect.status} tone="status" />
        </div>
      </div>

      <form id={"approve-#{@draft.id}"} phx-submit="approve" class="mt-4">
        <input type="hidden" name="draft_id" value={@draft.id} /> <textarea
          name="body"
          rows="5"
          class="w-full rounded-lg border border-zinc-300 bg-zinc-50 px-3 py-2 text-sm leading-6 shadow-inner outline-none focus:border-zinc-500 focus:bg-white focus:ring-2 focus:ring-zinc-200"
        ><%= @draft.body %></textarea>
        <div class="mt-3 flex flex-wrap items-center gap-2">
          <.button type="submit" phx-disable-with="Approving...">
            <.icon name="hero-check" class="size-4" /> Approve
          </.button>

          <button
            type="button"
            phx-click="reject"
            phx-value-id={@draft.id}
            class="inline-flex min-h-9 items-center gap-2 rounded-lg bg-rose-600 px-3 py-2 text-sm font-semibold text-white shadow-sm hover:bg-rose-500"
          >
            <.icon name="hero-x-mark" class="size-4" /> Reject
          </button>

          <.link
            navigate={~p"/approvals/#{@draft.id}"}
            class="inline-flex min-h-9 items-center gap-2 rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm font-semibold text-zinc-700 shadow-sm hover:bg-zinc-50"
          >
            <.icon name="hero-eye" class="size-4" /> Review
          </.link>

          <.link
            :if={@prospect.linkedin_url}
            href={@prospect.linkedin_url}
            target="_blank"
            rel="noreferrer"
            class="ml-auto text-sm font-medium text-zinc-500 hover:text-zinc-900"
          >
            LinkedIn
          </.link>
        </div>
      </form>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :tone, :string, default: nil

  defp score(assigns) do
    ~H"""
    <div class="min-w-20 rounded-lg border border-zinc-200 px-3 py-2">
      <div class="text-[11px] uppercase text-zinc-400">{@label}</div>

      <div class={["truncate text-sm font-semibold", score_class(@tone)]}>{@value}</div>
    </div>
    """
  end

  defp approval_flash(%{kind: "message"}), do: "Approved. Workflow resumed."
  defp approval_flash(_draft), do: "Approved."

  defp score_class("priority"), do: "text-emerald-700"
  defp score_class("discard"), do: "text-zinc-400"
  defp score_class("warmth"), do: "text-amber-700"
  defp score_class(_), do: "text-zinc-800"

  defp format_time(nil), do: ""
  defp format_time(datetime), do: Calendar.strftime(datetime, "%b %d %H:%M")
end
