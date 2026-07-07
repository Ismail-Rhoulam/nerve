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
     |> assign(:review, review)
     |> assign(:draft_body, review.draft.body)}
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
  def handle_event("edit", %{"body" => body}, socket) do
    {:noreply, assign(socket, :draft_body, body)}
  end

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
    assigns = assign(assigns, :body_metrics, body_metrics(assigns.draft_body))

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

    <div class="mt-4 grid gap-5 xl:grid-cols-[18rem_minmax(0,1fr)_18rem]">
      <section class="nerve-panel p-4 text-sm">
        <div class="flex items-center gap-3">
          <span class="flex size-10 items-center justify-center rounded-lg bg-blue-50 text-blue-700">
            <.icon name="hero-user-circle" class="size-5" />
          </span>

          <div>
            <h2 class="font-semibold text-zinc-950">Prospect</h2>

            <p class="text-xs text-zinc-500">{@review.prospect.status}</p>
          </div>
        </div>

        <div class="mt-4 space-y-3">
          <.fact label="Name" value={@review.prospect.full_name || "-"} />
          <.fact label="Role" value={@review.prospect.title || "-"} />
          <.fact label="Company" value={@review.prospect.company_name || "-"} />
        </div>

        <div class="mt-5 grid grid-cols-2 gap-2">
          <.score
            label="Fit"
            value={@review.prospect.fit_score || "-"}
            tone={@review.prospect.fit_band}
          />
          <.score label="Warmth" value={@review.prospect.warmth_score || 0} tone="warmth" />
        </div>

        <div class="mt-4 space-y-3">
          <.fact label="Connected" value={if @review.prospect.connected, do: "yes", else: "no"} />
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

      <section class="nerve-panel overflow-hidden">
        <div class="border-b border-zinc-200 bg-zinc-50 px-4 py-3">
          <div class="flex flex-wrap items-center justify-between gap-3">
            <div class="flex flex-wrap items-center gap-2">
              <span class="rounded-md bg-white px-2 py-1 text-xs font-semibold uppercase text-zinc-600 ring-1 ring-zinc-200">
                {@review.draft.kind}
              </span>
              <span class="text-xs font-medium text-zinc-500">{@review.draft.generated_by}</span>
              <span class="text-xs text-zinc-400">{format_time(@review.draft.inserted_at)}</span>
            </div>

            <span class={ready_badge_class(@body_metrics)}>
              {ready_label(@body_metrics)}
            </span>
          </div>
        </div>

        <form
          id={"approve-#{@review.draft.id}"}
          phx-change="edit"
          phx-submit="approve"
          class="p-4"
        >
          <input type="hidden" name="draft_id" value={@review.draft.id} /> <textarea
            name="body"
            rows="14"
            class="min-h-80 w-full resize-y rounded-lg border border-zinc-300 bg-white px-4 py-3 text-sm leading-6 shadow-inner outline-none focus:border-zinc-500 focus:ring-2 focus:ring-zinc-200"
          ><%= @draft_body %></textarea>
          <p :if={@review.draft.context_ref} class="mt-2 break-all text-xs text-zinc-500">
            {@review.draft.context_ref}
          </p>

          <div class="mt-4 flex flex-wrap items-center gap-2 border-t border-zinc-100 pt-4">
            <.button
              type="submit"
              disabled={String.trim(@draft_body) == ""}
              phx-disable-with="Approving..."
            >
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

      <aside class="space-y-4">
        <section class="nerve-panel p-4">
          <div class="flex items-center gap-3">
            <span class="flex size-10 items-center justify-center rounded-lg bg-emerald-50 text-emerald-700">
              <.icon name="hero-sparkles" class="size-5" />
            </span>

            <div>
              <h2 class="font-semibold text-zinc-950">Review signals</h2>
              <p class="text-xs text-zinc-500">{@body_metrics.words} words</p>
            </div>
          </div>

          <div class="mt-4 grid grid-cols-3 gap-2">
            <.metric label="Words" value={@body_metrics.words} />
            <.metric label="Chars" value={@body_metrics.characters} />
            <.metric label="Lines" value={@body_metrics.lines} />
          </div>

          <div class="mt-4 space-y-2">
            <.check_item
              label="Body"
              passed={!@body_metrics.empty?}
              pass_text="Ready"
              fail_text="Empty"
            />
            <.check_item
              label="Question"
              passed={@body_metrics.has_question?}
              pass_text="Present"
              fail_text="Missing"
            />
            <.check_item
              label="Length"
              passed={!@body_metrics.too_long?}
              pass_text="Focused"
              fail_text="Long"
            />
          </div>
        </section>

        <section class="nerve-panel p-4 text-sm">
          <p class="nerve-kicker">Draft source</p>
          <div class="mt-3 space-y-3">
            <.fact label="Kind" value={@review.draft.kind} />
            <.fact label="Generated" value={@review.draft.generated_by || "-"} />
            <.fact label="Created" value={format_time(@review.draft.inserted_at)} />
          </div>
        </section>
      </aside>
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

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :tone, :string, default: nil

  defp score(assigns) do
    ~H"""
    <div class="rounded-lg border border-zinc-200 bg-zinc-50 px-3 py-2">
      <div class="text-[11px] uppercase text-zinc-400">{@label}</div>
      <div class={["truncate text-sm font-semibold", score_class(@tone)]}>{@value}</div>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true

  defp metric(assigns) do
    ~H"""
    <div class="rounded-lg bg-zinc-50 px-2 py-2 text-center ring-1 ring-zinc-200">
      <div class="text-[11px] uppercase text-zinc-400">{@label}</div>
      <div class="mt-0.5 text-sm font-semibold text-zinc-950">{@value}</div>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :passed, :boolean, required: true
  attr :pass_text, :string, required: true
  attr :fail_text, :string, required: true

  defp check_item(assigns) do
    ~H"""
    <div class="flex items-center justify-between gap-3 rounded-lg border border-zinc-200 px-3 py-2">
      <span class="text-sm font-medium text-zinc-700">{@label}</span>
      <span class={check_class(@passed)}>
        <.icon
          name={if @passed, do: "hero-check", else: "hero-exclamation-triangle"}
          class="size-3.5"
        />
        {if @passed, do: @pass_text, else: @fail_text}
      </span>
    </div>
    """
  end

  defp approval_flash(%{kind: "message"}), do: "Approved. Workflow resumed."
  defp approval_flash(_draft), do: "Approved."

  defp format_time(nil), do: ""
  defp format_time(datetime), do: Calendar.strftime(datetime, "%b %d %H:%M")

  defp body_metrics(body) when is_binary(body) do
    trimmed = String.trim(body)
    words = Regex.scan(~r/[[:alnum:]]+/u, body) |> length()

    %{
      characters: String.length(body),
      words: words,
      lines: body |> String.split("\n", trim: false) |> length(),
      empty?: trimmed == "",
      has_question?: String.contains?(body, "?"),
      too_long?: words > 90 or String.length(body) > 600
    }
  end

  defp body_metrics(_body), do: body_metrics("")

  defp ready_label(%{empty?: true}), do: "Needs edit"
  defp ready_label(%{too_long?: true}), do: "Review length"
  defp ready_label(_metrics), do: "Ready"

  defp ready_badge_class(%{empty?: true}),
    do:
      "inline-flex items-center rounded-md bg-rose-50 px-2 py-1 text-xs font-semibold text-rose-700 ring-1 ring-rose-200"

  defp ready_badge_class(%{too_long?: true}),
    do:
      "inline-flex items-center rounded-md bg-amber-50 px-2 py-1 text-xs font-semibold text-amber-800 ring-1 ring-amber-200"

  defp ready_badge_class(_metrics),
    do:
      "inline-flex items-center rounded-md bg-emerald-50 px-2 py-1 text-xs font-semibold text-emerald-700 ring-1 ring-emerald-200"

  defp check_class(true),
    do:
      "inline-flex items-center gap-1 rounded-md bg-emerald-50 px-2 py-1 text-xs font-semibold text-emerald-700 ring-1 ring-emerald-200"

  defp check_class(false),
    do:
      "inline-flex items-center gap-1 rounded-md bg-amber-50 px-2 py-1 text-xs font-semibold text-amber-800 ring-1 ring-amber-200"

  defp score_class("priority"), do: "text-emerald-700"
  defp score_class("discard"), do: "text-zinc-400"
  defp score_class("warmth"), do: "text-amber-700"
  defp score_class(_), do: "text-zinc-800"
end
