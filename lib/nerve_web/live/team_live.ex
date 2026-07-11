defmodule NerveWeb.TeamLive do
  @moduledoc "Workspace team surface: tenant-scoped members, roles, and operator context."
  use NerveWeb, :live_view

  alias Nerve.Accounts

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Team")
     |> assign(:can_manage_team, Accounts.can?(socket.assigns.current_user, :manage_team))
     |> load_team()}
  end

  @impl true
  def handle_event("update_role", %{"_id" => id, "role" => role}, socket) do
    cond do
      not Accounts.can?(socket.assigns.current_user, :manage_team) ->
        {:noreply, put_flash(socket, :error, "You do not have permission for this action.")}

      id == socket.assigns.current_user.id ->
        {:noreply, put_flash(socket, :error, "You cannot change your own role.")}

      true ->
        tenant = socket.assigns.current_tenant
        member = Enum.find(socket.assigns.members, &(&1.id == id))

        case member && Accounts.update_user_role(tenant, member, role) do
          {:ok, _updated} ->
            {:noreply, socket |> put_flash(:info, "Role updated.") |> load_team()}

          _ ->
            {:noreply, put_flash(socket, :error, "Could not update this role.")}
        end
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Team
      <:subtitle>Workspace members and operational roles.</:subtitle>
    </.header>

    <section class="mb-5 grid gap-4 sm:grid-cols-2 xl:grid-cols-5">
      <.stat label="Members" value={@team_stats.total} icon="hero-users" />
      <.stat label="Admins" value={@team_stats.admins} icon="hero-shield-check" tone="emerald" />
      <.stat label="Operators" value={@team_stats.operators} icon="hero-bolt" tone="blue" />
      <.stat label="Reviewers" value={@team_stats.reviewers} icon="hero-check-badge" tone="amber" />
      <.stat label="Workspace" value={@current_tenant.name} icon="hero-building-office" tone="zinc" />
    </section>

    <section class="nerve-panel mb-5 p-4">
      <div class="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
        <div class="flex items-center gap-3">
          <span class="flex size-10 items-center justify-center rounded-lg bg-zinc-950 text-white">
            <.icon name="hero-user-circle" class="size-5" />
          </span>

          <div>
            <p class="font-semibold text-zinc-950">{@current_user.email}</p>
            <p class="text-sm text-zinc-500">Signed in as {role_label(@current_user.role)}</p>
          </div>
        </div>

        <.pill tone={role_tone(@current_user.role)}>{role_label(@current_user.role)}</.pill>
      </div>
    </section>

    <section class="nerve-panel mb-5 p-4">
      <p class="nerve-kicker">Role permissions</p>
      <div class="mt-3 grid gap-3 md:grid-cols-2 xl:grid-cols-4">
        <.role_card
          role="admin"
          title="Admin"
          description="Manages team, integrations, workflows, prospects, and approvals."
        />
        <.role_card
          role="operator"
          title="Operator"
          description="Runs prospect workflows, drafts outreach, records replies, and marks SQL."
        />
        <.role_card
          role="reviewer"
          title="Reviewer"
          description="Reviews, edits, approves, and rejects outreach drafts."
        />
        <.role_card
          role="viewer"
          title="Viewer"
          description="Can inspect workspace data without changing operational state."
        />
      </div>
    </section>

    <.table id="team-members" rows={@members} row_id={fn member -> "member-#{member.id}" end}>
      <:col :let={member} label="Member">
        <div class="min-w-56">
          <div class="font-semibold text-zinc-950">{member.email}</div>
          <div class="text-xs text-zinc-500">{member.id}</div>
        </div>
      </:col>

      <:col :let={member} label="Role">
        <.pill tone={role_tone(member.role)}>{role_label(member.role)}</.pill>
      </:col>

      <:col :let={member} label="Status">
        <.pill tone={if member.confirmed_at, do: "emerald", else: "amber"}>
          {if member.confirmed_at, do: "Confirmed", else: "Active"}
        </.pill>
      </:col>

      <:col :let={member} label="Joined">
        <span class="text-zinc-600">{format_time(member.inserted_at)}</span>
      </:col>

      <:col :let={member} label="">
        <span :if={member.id == @current_user.id} class="text-sm font-medium text-zinc-500">
          You
        </span>

        <form
          :if={@can_manage_team and member.id != @current_user.id}
          id={"role-#{member.id}"}
          phx-submit="update_role"
          class="flex items-center justify-end gap-2"
        >
          <input type="hidden" name="_id" value={member.id} />
          <select
            name="role"
            class="rounded-lg border border-zinc-300 bg-white px-2 py-1.5 text-sm shadow-sm outline-none focus:border-zinc-500 focus:ring-2 focus:ring-zinc-200"
          >
            <option
              :for={role <- Accounts.roles()}
              value={role}
              selected={role == member.role}
            >
              {role_label(role)}
            </option>
          </select>
          <button
            type="submit"
            class="inline-flex min-h-9 items-center gap-2 rounded-lg bg-zinc-950 px-3 py-2 text-sm font-semibold text-white shadow-sm hover:bg-zinc-800"
          >
            <.icon name="hero-check" class="size-4" /> Save
          </button>
        </form>
      </:col>
    </.table>
    """
  end

  attr :role, :string, required: true
  attr :title, :string, required: true
  attr :description, :string, required: true

  defp role_card(assigns) do
    ~H"""
    <div class="rounded-lg border border-zinc-200 bg-zinc-50 p-3">
      <.pill tone={role_tone(@role)}>{@title}</.pill>
      <p class="mt-2 text-sm leading-6 text-zinc-600">{@description}</p>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :icon, :string, required: true
  attr :tone, :string, default: "zinc"

  defp stat(assigns) do
    ~H"""
    <div class="nerve-panel p-4">
      <div class="flex items-center justify-between gap-3">
        <div class="min-w-0">
          <p class="nerve-kicker">{@label}</p>
          <p class="mt-1 truncate text-2xl font-semibold text-zinc-950">{@value}</p>
        </div>

        <span class={["rounded-lg p-2", stat_icon_class(@tone)]}>
          <.icon name={@icon} class="size-5" />
        </span>
      </div>
    </div>
    """
  end

  attr :tone, :string, default: "zinc"
  slot :inner_block, required: true

  defp pill(assigns) do
    ~H"""
    <span class={[
      "inline-flex items-center rounded-md px-2 py-1 text-xs font-semibold",
      pill_class(@tone)
    ]}>
      {render_slot(@inner_block)}
    </span>
    """
  end

  defp team_stats(members) do
    %{
      total: length(members),
      admins: Enum.count(members, &(&1.role == "admin")),
      operators: Enum.count(members, &(&1.role == "operator")),
      reviewers: Enum.count(members, &(&1.role == "reviewer")),
      viewers: Enum.count(members, &(&1.role == "viewer"))
    }
  end

  defp role_label("admin"), do: "Admin"
  defp role_label("operator"), do: "Operator"
  defp role_label("reviewer"), do: "Reviewer"
  defp role_label("viewer"), do: "Viewer"
  defp role_label(role), do: role || "Member"

  defp role_tone("admin"), do: "emerald"
  defp role_tone("operator"), do: "blue"
  defp role_tone("reviewer"), do: "amber"
  defp role_tone("viewer"), do: "zinc"
  defp role_tone(_), do: "zinc"

  defp pill_class("emerald"), do: "bg-emerald-50 text-emerald-700 ring-1 ring-emerald-200"
  defp pill_class("blue"), do: "bg-blue-50 text-blue-700 ring-1 ring-blue-200"
  defp pill_class("amber"), do: "bg-amber-50 text-amber-800 ring-1 ring-amber-200"
  defp pill_class(_), do: "bg-zinc-100 text-zinc-600 ring-1 ring-zinc-200"

  defp stat_icon_class("emerald"), do: "bg-emerald-50 text-emerald-700"
  defp stat_icon_class("blue"), do: "bg-blue-50 text-blue-700"
  defp stat_icon_class("amber"), do: "bg-amber-50 text-amber-700"
  defp stat_icon_class(_), do: "bg-zinc-100 text-zinc-600"

  defp format_time(nil), do: "-"
  defp format_time(datetime), do: Calendar.strftime(datetime, "%b %d %Y")

  defp load_team(socket) do
    members = Accounts.list_users(socket.assigns.current_tenant)

    socket
    |> assign(:members, members)
    |> assign(:team_stats, team_stats(members))
  end
end
