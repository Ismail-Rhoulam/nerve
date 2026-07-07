defmodule NerveWeb.TeamLive do
  @moduledoc "Workspace team surface: tenant-scoped members, roles, and operator context."
  use NerveWeb, :live_view

  alias Nerve.Accounts

  @impl true
  def mount(_params, _session, socket) do
    members = Accounts.list_users(socket.assigns.current_tenant)

    {:ok,
     socket
     |> assign(page_title: "Team")
     |> assign(:members, members)
     |> assign(:team_stats, team_stats(members))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Team
      <:subtitle>Workspace members and operational roles.</:subtitle>
    </.header>

    <section class="mb-5 grid gap-4 sm:grid-cols-2 xl:grid-cols-4">
      <.stat label="Members" value={@team_stats.total} icon="hero-users" />
      <.stat label="Admins" value={@team_stats.admins} icon="hero-shield-check" tone="emerald" />
      <.stat label="Operators" value={@team_stats.operators} icon="hero-bolt" tone="blue" />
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
      </:col>
    </.table>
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
      operators: Enum.count(members, &(&1.role == "operator"))
    }
  end

  defp role_label("admin"), do: "Admin"
  defp role_label("operator"), do: "Operator"
  defp role_label(role), do: role || "Member"

  defp role_tone("admin"), do: "emerald"
  defp role_tone("operator"), do: "blue"
  defp role_tone(_), do: "zinc"

  defp pill_class("emerald"), do: "bg-emerald-50 text-emerald-700 ring-1 ring-emerald-200"
  defp pill_class("blue"), do: "bg-blue-50 text-blue-700 ring-1 ring-blue-200"
  defp pill_class("amber"), do: "bg-amber-50 text-amber-800 ring-1 ring-amber-200"
  defp pill_class(_), do: "bg-zinc-100 text-zinc-600 ring-1 ring-zinc-200"

  defp stat_icon_class("emerald"), do: "bg-emerald-50 text-emerald-700"
  defp stat_icon_class("blue"), do: "bg-blue-50 text-blue-700"
  defp stat_icon_class(_), do: "bg-zinc-100 text-zinc-600"

  defp format_time(nil), do: "-"
  defp format_time(datetime), do: Calendar.strftime(datetime, "%b %d %Y")
end
