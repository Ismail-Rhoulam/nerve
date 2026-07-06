defmodule NerveWeb.ApprovalDraftLive do
  @moduledoc "Detailed human review surface for a single outreach draft."
  use NerveWeb, :live_view

  alias Nerve.{Outreach, Workflows}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    tenant = socket.assigns.current_tenant
    if connected?(socket), do: Phoenix.PubSub.subscribe(Nerve.PubSub, Outreach.topic(tenant))

    review = Outreach.get_review!(tenant, id)

    {:ok,
     socket
     |> assign(page_title: "Review draft")
     |> assign(:review, review)}
  end

  @impl true
  def handle_info({:draft_resolved, draft}, %{assigns: %{review: %{id: id}}} = socket)
      when draft.id == id do
    {:noreply,
     socket
     |> put_flash(:info, "Draft already resolved.")
     |> push_navigate(to: ~p"/approvals")}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("approve", %{"draft_id" => id, "body" => body}, socket) do
    %{current_tenant: tenant, current_user: user} = socket.assigns

    case Outreach.approve_draft(tenant, id, %{"body" => body}, user.id) do
      {:ok, draft} ->
        Workflows.resume_after_approval(tenant, draft.prospect_id, draft)

        {:noreply,
         socket
         |> put_flash(:info, approval_flash(draft))
         |> push_navigate(to: ~p"/approvals")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Could not approve this draft.")}
    end
  end

  def handle_event("reject", %{"id" => id}, socket) do
    %{current_tenant: tenant, current_user: user} = socket.assigns

    case Outreach.reject_draft(tenant, id, user.id) do
      {:ok, _draft} ->
        {:noreply,
         socket
         |> put_flash(:info, "Draft rejected.")
         |> push_navigate(to: ~p"/approvals")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Could not reject this draft.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Review draft
      <:subtitle>{@review.prospect.full_name || "Prospect"} - {@review.draft.kind}</:subtitle>
      <:actions>
        <.link
          navigate={~p"/approvals"}
          class="inline-flex min-h-9 items-center gap-2 rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm font-semibold text-zinc-700 shadow-sm hover:bg-zinc-50"
        >
          <.icon name="hero-arrow-left" class="size-4" /> Back
        </.link>
      </:actions>
    </.header>

    <div class="mt-4 grid gap-6 lg:grid-cols-3">
      <section class="nerve-panel p-4 text-sm">
        <div class="flex items-center gap-3">
          <span class="flex size-10 items-center justify-center rounded-lg bg-blue-50 text-blue-700">
            <.icon name="hero-user-circle" class="size-5" />
          </span>
          <div>
            <h2 class="font-semibold text-zinc-950">Prospect</h2>
            <p class="text-xs text-zinc-500">Context for approval</p>
          </div>
        </div>
        <div class="mt-4 space-y-3">
          <.fact label="Name" value={@review.prospect.full_name || "-"} />
          <.fact label="Role" value={@review.prospect.title || "-"} />
          <.fact label="Company" value={@review.prospect.company_name || "-"} />
          <.fact
            label="Fit"
            value={"#{@review.prospect.fit_score || "-"} #{band(@review.prospect.fit_band)}"}
          />
          <.fact label="Warmth" value={@review.prospect.warmth_score || 0} />
          <.fact label="Connected" value={if @review.prospect.connected, do: "yes", else: "no"} />
          <.fact label="Status" value={@review.prospect.status} />
        </div>

        <.link
          :if={@review.prospect.linkedin_url}
          href={@review.prospect.linkedin_url}
          target="_blank"
          rel="noreferrer"
          class="mt-5 inline-flex items-center gap-2 text-sm font-semibold text-zinc-700 hover:text-zinc-950"
        >
          <.icon name="hero-arrow-top-right-on-square" class="size-4" /> LinkedIn
        </.link>
      </section>

      <section class="nerve-panel p-4 lg:col-span-2">
        <div class="mb-3 flex flex-wrap items-center gap-2">
          <span class="rounded-md bg-zinc-100 px-2 py-1 text-xs font-semibold uppercase text-zinc-600 ring-1 ring-zinc-200">
            {@review.draft.kind}
          </span>
          <span class="text-xs text-zinc-400">{@review.draft.generated_by}</span>
          <span class="text-xs text-zinc-400">{format_time(@review.draft.inserted_at)}</span>
        </div>

        <form id={"approve-#{@review.draft.id}"} phx-submit="approve">
          <input type="hidden" name="draft_id" value={@review.draft.id} />
          <textarea
            name="body"
            rows="12"
            class="w-full rounded-lg border border-zinc-300 bg-zinc-50 px-3 py-2 text-sm leading-6 shadow-inner outline-none focus:border-zinc-500 focus:bg-white focus:ring-2 focus:ring-zinc-200"
          ><%= @review.draft.body %></textarea>

          <p :if={@review.draft.context_ref} class="mt-2 break-all text-xs text-zinc-500">
            {@review.draft.context_ref}
          </p>

          <div class="mt-4 flex flex-wrap gap-2">
            <.button type="submit" phx-disable-with="Approving...">
              <.icon name="hero-check" class="size-4" /> Approve
            </.button>
            <button
              type="button"
              phx-click="reject"
              phx-value-id={@review.draft.id}
              class="inline-flex min-h-9 items-center gap-2 rounded-lg bg-rose-600 px-3 py-2 text-sm font-semibold text-white shadow-sm hover:bg-rose-500"
            >
              <.icon name="hero-x-mark" class="size-4" /> Reject
            </button>
          </div>
        </form>
      </section>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true

  defp fact(assigns) do
    ~H"""
    <div class="flex items-start justify-between gap-4">
      <span class="text-zinc-500">{@label}</span>
      <span class="max-w-48 break-words text-right font-medium text-zinc-900">{@value}</span>
    </div>
    """
  end

  defp approval_flash(%{kind: "message"}), do: "Approved. Workflow resumed."
  defp approval_flash(_draft), do: "Approved."

  defp band(nil), do: ""
  defp band(value), do: "(#{value})"

  defp format_time(nil), do: ""
  defp format_time(datetime), do: Calendar.strftime(datetime, "%b %d %H:%M")
end
