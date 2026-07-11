defmodule NerveWeb.ApprovalQueueLive do
  @moduledoc """
  The real-time human approval queue (.docs/02, .docs/05). Drafts stream in as the
  LLM/workers produce them (per-tenant PubSub); a human approves/edits/rejects and
  the row disappears for every connected approver. The LiveView NEVER flips status
  itself — `Nerve.Outreach.approve_draft/4` owns the transition and the broadcast.
  """
  use NerveWeb, :live_view

  alias Nerve.Outreach

  @impl true
  def mount(_params, _session, socket) do
    tenant = socket.assigns.current_tenant
    if connected?(socket), do: Phoenix.PubSub.subscribe(Nerve.PubSub, Outreach.topic(tenant))

    {:ok,
     socket
     |> assign(page_title: "Approvals")
     |> stream(:drafts, Outreach.list_pending(tenant))}
  end

  @impl true
  def handle_info({:draft_created, draft}, socket),
    do: {:noreply, stream_insert(socket, :drafts, draft, at: 0)}

  def handle_info({:draft_resolved, draft}, socket),
    do: {:noreply, stream_delete(socket, :drafts, draft)}

  @impl true
  def handle_event("approve", %{"draft_id" => id, "body" => body}, socket) do
    %{current_tenant: tenant, current_user: user} = socket.assigns

    case Outreach.approve_draft(tenant, id, %{"body" => body}, user.id) do
      {:ok, draft} ->
        {:noreply,
         socket
         |> put_flash(:info, "Approved — human gate cleared. Post/send it, then mark dispatched.")
         |> stream_delete(:drafts, draft)}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Could not approve this draft.")}
    end
  end

  def handle_event("reject", %{"id" => id}, socket) do
    %{current_tenant: tenant, current_user: user} = socket.assigns
    {:ok, draft} = Outreach.reject_draft(tenant, id, user.id)
    {:noreply, stream_delete(socket, :drafts, draft)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Approval queue
      <:subtitle>No comment or DM is ever sent without a human approval here (.docs/05).</:subtitle>
    </.header>

    <div id="approvals" phx-update="stream" class="mt-4 space-y-3 has-[*]:[&_#queue-empty]:hidden">
      <div :for={{dom_id, draft} <- @streams.drafts} id={dom_id}>
        <.draft_card draft={draft} />
      </div>
      <div
        id="queue-empty"
        class="hidden only:block rounded-lg border border-dashed border-zinc-300 p-8 text-center text-zinc-500"
      >
        No drafts awaiting approval.
      </div>
    </div>
    """
  end

  attr :draft, :map, required: true

  defp draft_card(assigns) do
    ~H"""
    <div class="rounded-xl border border-zinc-200 bg-white p-4">
      <div class="mb-2 flex items-center justify-between">
        <span class="rounded bg-zinc-100 px-2 py-0.5 text-xs font-medium uppercase text-zinc-600">
          {@draft.kind}
        </span>
        <span class="text-xs text-zinc-400">{@draft.generated_by}</span>
      </div>
      <form phx-submit="approve">
        <input type="hidden" name="draft_id" value={@draft.id} />
        <textarea
          name="body"
          rows="3"
          class="w-full rounded-lg border border-zinc-300 px-3 py-2 text-sm"
        ><%= @draft.body %></textarea>
        <div class="mt-2 flex gap-2">
          <.button type="submit">Approve</.button>
          <.button
            type="button"
            phx-click="reject"
            phx-value-id={@draft.id}
            class="bg-rose-600 hover:bg-rose-500"
          >
            Reject
          </.button>
        </div>
      </form>
    </div>
    """
  end
end
