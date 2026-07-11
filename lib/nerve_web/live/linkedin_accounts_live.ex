defmodule NerveWeb.LinkedInAccountsLive do
  @moduledoc "Operator surface for LinkedIn account safety boundaries."
  use NerveWeb, :live_view

  alias Nerve.{Accounts, BrowserOps, LinkedInAccounts, Scheduler}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "LinkedIn accounts")
     |> assign(
       :can_manage_linkedin,
       Accounts.can?(socket.assigns.current_user, :manage_integrations)
     )
     |> load_accounts()}
  end

  @impl true
  def handle_event("create_account", %{"account" => attrs}, socket) do
    with :ok <- authorize(socket) do
      create_account(socket, attrs)
    else
      {:error, :unauthorized} ->
        {:noreply,
         put_flash(socket, :error, "You do not have permission to manage LinkedIn accounts.")}
    end
  end

  @impl true
  def handle_event("save_proxy", %{"_id" => id, "proxy" => attrs}, socket) do
    with :ok <- authorize(socket) do
      save_proxy(socket, id, attrs)
    else
      {:error, :unauthorized} ->
        {:noreply,
         put_flash(socket, :error, "You do not have permission to manage LinkedIn proxies.")}
    end
  end

  @impl true
  def handle_event("pause_account", %{"id" => id}, socket) do
    with :ok <- authorize(socket) do
      tenant = socket.assigns.current_tenant
      account = LinkedInAccounts.get!(tenant, id)

      case LinkedInAccounts.pause(tenant, account, "operator_pause") do
        {:ok, _account} ->
          {:noreply, socket |> put_flash(:info, "LinkedIn account paused.") |> load_accounts()}

        {:error, _changeset} ->
          {:noreply, put_flash(socket, :error, "Could not pause this LinkedIn account.")}
      end
    else
      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "You do not have permission to pause accounts.")}
    end
  end

  @impl true
  def handle_event("reactivate_account", %{"id" => id}, socket) do
    with :ok <- authorize(socket) do
      reactivate_account(socket, id)
    else
      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "You do not have permission to activate accounts.")}
    end
  end

  @impl true
  def handle_event("require_reauth", %{"id" => id}, socket) do
    with :ok <- authorize(socket) do
      tenant = socket.assigns.current_tenant
      account = LinkedInAccounts.get!(tenant, id)

      case LinkedInAccounts.require_reauth(tenant, account) do
        {:ok, _account} ->
          {:noreply,
           socket
           |> put_flash(:info, "LinkedIn account marked for re-auth.")
           |> load_accounts()}

        {:error, _changeset} ->
          {:noreply, put_flash(socket, :error, "Could not mark this account for re-auth.")}
      end
    else
      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "You do not have permission to update accounts.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      LinkedIn accounts
      <:subtitle>
        Dedicated sessions, proxies, quotas, and health state for outreach identities.
      </:subtitle>
    </.header>

    <section class="mb-5 grid gap-4 sm:grid-cols-2 xl:grid-cols-4">
      <.stat label="Accounts" value={length(@rows)} icon="hero-identification" />
      <.stat label="Active" value={count_status(@rows, "active")} icon="hero-bolt" tone="emerald" />
      <.stat
        label="Paused"
        value={count_status(@rows, "paused")}
        icon="hero-pause-circle"
        tone="amber"
      />
      <.stat
        label="Re-auth"
        value={count_status(@rows, "reauth_required")}
        icon="hero-key"
        tone="rose"
      />
    </section>

    <section class="nerve-panel mb-5 p-4">
      <div class="flex flex-col gap-3 lg:flex-row lg:items-end lg:justify-between">
        <div>
          <p class="nerve-kicker">Add account</p>
          <h2 class="mt-1 text-lg font-semibold text-zinc-950">New LinkedIn identity</h2>
          <p class="mt-1 text-sm text-zinc-600">
            Each identity gets isolated quota counters, session storage, and proxy routing.
          </p>
        </div>
      </div>

      <form
        id="create-linkedin-account"
        phx-submit="create_account"
        class="mt-4 grid gap-4 border-t border-zinc-100 pt-4 lg:grid-cols-[1.2fr_1.2fr_1fr_auto]"
      >
        <div>
          <label for="account-label" class="block text-sm font-medium text-zinc-700">Label</label>
          <input
            id="account-label"
            name="account[label]"
            type="text"
            placeholder="AE France"
            disabled={!@can_manage_linkedin}
            class="mt-1 block w-full rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm outline-none focus:border-zinc-500 focus:ring-2 focus:ring-zinc-200 disabled:cursor-not-allowed disabled:bg-zinc-100"
          />
        </div>

        <div>
          <label for="account-session-key" class="block text-sm font-medium text-zinc-700">
            Session key
          </label>
          <input
            id="account-session-key"
            name="account[session_key]"
            type="text"
            placeholder="auto-generated if empty"
            disabled={!@can_manage_linkedin}
            class="mt-1 block w-full rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm outline-none focus:border-zinc-500 focus:ring-2 focus:ring-zinc-200 disabled:cursor-not-allowed disabled:bg-zinc-100"
          />
        </div>

        <div>
          <label for="account-timezone" class="block text-sm font-medium text-zinc-700">Timezone</label>
          <input
            id="account-timezone"
            name="account[timezone]"
            type="text"
            value={@current_tenant.timezone}
            disabled={!@can_manage_linkedin}
            class="mt-1 block w-full rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm outline-none focus:border-zinc-500 focus:ring-2 focus:ring-zinc-200 disabled:cursor-not-allowed disabled:bg-zinc-100"
          />
        </div>

        <div class="flex items-end">
          <button
            type="submit"
            disabled={!@can_manage_linkedin}
            class={[
              "inline-flex min-h-10 w-full items-center justify-center gap-2 rounded-lg px-3 py-2 text-sm font-semibold shadow-sm",
              @can_manage_linkedin && "bg-zinc-950 text-white hover:bg-zinc-800",
              !@can_manage_linkedin && "cursor-not-allowed bg-zinc-200 text-zinc-500"
            ]}
          >
            <.icon name="hero-plus" class="size-4" /> Add
          </button>
        </div>
      </form>
    </section>

    <div class="grid gap-5 xl:grid-cols-2">
      <article :for={row <- @rows} id={"linkedin-account-#{row.account.id}"} class="nerve-panel p-4">
        <div class="flex flex-col gap-4 sm:flex-row sm:items-start sm:justify-between">
          <div class="min-w-0">
            <div class="flex flex-wrap items-center gap-2">
              <h2 class="truncate text-lg font-semibold text-zinc-950">{row.account.label}</h2>
              <.pill :if={row.account.is_default} tone="blue">Default</.pill>
              <.pill tone={status_tone(row.account.status)}>{status_label(row.account.status)}</.pill>
              <.pill tone={health_tone(row.account.health_status)}>
                {health_label(row.account.health_status)}
              </.pill>
            </div>

            <p class="mt-1 truncate text-sm text-zinc-500">{row.account.id}</p>
          </div>

          <div class="flex flex-wrap gap-2">
            <button
              type="button"
              phx-click="require_reauth"
              phx-value-id={row.account.id}
              disabled={!@can_manage_linkedin}
              class={secondary_button_class(@can_manage_linkedin)}
            >
              <.icon name="hero-key" class="size-4" /> Re-auth
            </button>

            <button
              :if={row.account.status == "active"}
              type="button"
              phx-click="pause_account"
              phx-value-id={row.account.id}
              disabled={!@can_manage_linkedin}
              class={secondary_button_class(@can_manage_linkedin)}
            >
              <.icon name="hero-pause" class="size-4" /> Pause
            </button>

            <button
              :if={row.account.status != "active"}
              type="button"
              phx-click="reactivate_account"
              phx-value-id={row.account.id}
              disabled={!@can_manage_linkedin}
              class={primary_button_class(@can_manage_linkedin)}
            >
              <.icon name="hero-play" class="size-4" /> Activate
            </button>
          </div>
        </div>

        <div class="mt-4 grid gap-3 sm:grid-cols-2">
          <.fact label="Session file" value={session_file(row.account)} icon="hero-circle-stack" />
          <.fact
            label="Timezone"
            value={row.account.timezone || @current_tenant.timezone}
            icon="hero-clock"
          />
          <.fact
            label="Daily left"
            value={"#{row.quota.daily_remaining}/#{row.quota.daily_cap}"}
            icon="hero-bolt"
          />
          <.fact
            label="Weekly connect"
            value={"#{row.quota.weekly_connection_remaining}/#{row.quota.weekly_connection_cap}"}
            icon="hero-link"
          />
        </div>

        <div class="mt-4 rounded-lg border border-zinc-200 bg-zinc-50 p-3">
          <div class="flex flex-col gap-3 md:flex-row md:items-center md:justify-between">
            <div class="min-w-0">
              <p class="nerve-kicker">Proxy</p>
              <p class="mt-1 truncate text-sm font-medium text-zinc-800">
                {proxy_label(row.proxy)}
              </p>
            </div>

            <.pill tone={proxy_tone(row.proxy)}>{proxy_status(row.proxy)}</.pill>
          </div>

          <form
            id={"proxy-form-#{row.account.id}"}
            phx-submit="save_proxy"
            class="mt-3 grid gap-3 lg:grid-cols-[1.5fr_1fr_auto]"
          >
            <input type="hidden" name="_id" value={row.account.id} />
            <div>
              <label
                for={"proxy-url-#{row.account.id}"}
                class="block text-sm font-medium text-zinc-700"
              >
                Proxy URL
              </label>
              <input
                id={"proxy-url-#{row.account.id}"}
                name="proxy[proxy_url]"
                type="text"
                value={proxy_value(row.proxy)}
                placeholder="http://user:pass@proxy.example:8000"
                disabled={!@can_manage_linkedin}
                class="mt-1 block w-full rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm outline-none focus:border-zinc-500 focus:ring-2 focus:ring-zinc-200 disabled:cursor-not-allowed disabled:bg-zinc-100"
              />
            </div>

            <div>
              <label
                for={"proxy-ref-#{row.account.id}"}
                class="block text-sm font-medium text-zinc-700"
              >
                Provider ref
              </label>
              <input
                id={"proxy-ref-#{row.account.id}"}
                name="proxy[provider_ref]"
                type="text"
                value={row.proxy && row.proxy.provider_ref}
                placeholder="brightdata-zone-1"
                disabled={!@can_manage_linkedin}
                class="mt-1 block w-full rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm outline-none focus:border-zinc-500 focus:ring-2 focus:ring-zinc-200 disabled:cursor-not-allowed disabled:bg-zinc-100"
              />
            </div>

            <div class="flex items-end">
              <button
                type="submit"
                disabled={!@can_manage_linkedin}
                class={primary_button_class(@can_manage_linkedin)}
              >
                <.icon name="hero-check" class="size-4" /> Save proxy
              </button>
            </div>
          </form>
        </div>

        <div
          :if={row.account.pause_reason}
          class="mt-3 rounded-lg border border-amber-200 bg-amber-50 p-3 text-sm text-amber-900"
        >
          <span class="font-semibold">Paused reason:</span> {humanize(row.account.pause_reason)}
        </div>
      </article>
    </div>
    """
  end

  defp create_account(socket, attrs) do
    attrs = compact(attrs)

    case LinkedInAccounts.create_account(socket.assigns.current_tenant, attrs) do
      {:ok, account} ->
        {:noreply,
         socket
         |> put_flash(:info, "LinkedIn account #{account.label} created.")
         |> load_accounts()}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Could not create this LinkedIn account.")}
    end
  end

  defp save_proxy(socket, id, attrs) do
    tenant = socket.assigns.current_tenant
    account = LinkedInAccounts.get!(tenant, id)
    proxy_url = attrs |> Map.get("proxy_url", "") |> String.trim()
    provider_ref = attrs |> Map.get("provider_ref", "") |> String.trim() |> blank_to_nil()

    if proxy_url == "" do
      {:noreply, put_flash(socket, :error, "Proxy URL is required.")}
    else
      case BrowserOps.provision_account_proxy(tenant, account, proxy_url, provider_ref) do
        {:ok, _assignment} ->
          maybe_reactivate_after_proxy(tenant, account)

          {:noreply,
           socket
           |> put_flash(:info, "Proxy saved for #{account.label}.")
           |> load_accounts()}

        {:error, _changeset} ->
          {:noreply, put_flash(socket, :error, "Could not save this proxy.")}
      end
    end
  end

  defp reactivate_account(socket, id) do
    tenant = socket.assigns.current_tenant
    account = LinkedInAccounts.get!(tenant, id)

    case BrowserOps.proxy_assignment_for(tenant, account) do
      %{status: "active"} ->
        case LinkedInAccounts.reactivate(tenant, account) do
          {:ok, _account} ->
            {:noreply,
             socket
             |> put_flash(:info, "LinkedIn account activated.")
             |> load_accounts()}

          {:error, _changeset} ->
            {:noreply, put_flash(socket, :error, "Could not activate this LinkedIn account.")}
        end

      _proxy ->
        {:noreply,
         put_flash(socket, :error, "Add an active proxy before activating this account.")}
    end
  end

  defp maybe_reactivate_after_proxy(
         tenant,
         %{status: "paused", pause_reason: reason} = account
       )
       when reason in ["proxy_not_configured", "proxy_not_active"] do
    LinkedInAccounts.reactivate(tenant, account)
  end

  defp maybe_reactivate_after_proxy(_tenant, _account), do: :ok

  defp load_accounts(socket) do
    tenant = socket.assigns.current_tenant

    rows =
      tenant
      |> LinkedInAccounts.list()
      |> Enum.map(fn account ->
        %{
          account: account,
          proxy: BrowserOps.proxy_assignment_for(tenant, account),
          quota: Scheduler.quota_snapshot_for_account(tenant, account)
        }
      end)

    assign(socket, :rows, rows)
  end

  defp authorize(socket) do
    if socket.assigns.can_manage_linkedin, do: :ok, else: {:error, :unauthorized}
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

        <span class={["rounded-lg p-2", icon_tone_class(@tone)]}>
          <.icon name={@icon} class="size-5" />
        </span>
      </div>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :icon, :string, required: true

  defp fact(assigns) do
    ~H"""
    <div class="rounded-lg border border-zinc-200 bg-zinc-50 p-3">
      <div class="flex items-start gap-3">
        <span class="rounded-lg bg-white p-2 text-zinc-500 ring-1 ring-zinc-200">
          <.icon name={@icon} class="size-4" />
        </span>

        <div class="min-w-0">
          <p class="text-xs font-semibold uppercase text-zinc-500">{@label}</p>
          <p class="mt-1 truncate text-sm font-semibold text-zinc-900">{@value || "-"}</p>
        </div>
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

  defp count_status(rows, status), do: Enum.count(rows, &(&1.account.status == status))

  defp proxy_value(nil), do: ""
  defp proxy_value(%{proxy_url: url}), do: url || ""

  defp proxy_label(nil), do: "No proxy configured"
  defp proxy_label(%{proxy_url: url}), do: redact_proxy(url)

  defp proxy_status(%{status: "active"}), do: "Active"
  defp proxy_status(%{status: status}), do: humanize(status)
  defp proxy_status(nil), do: "Missing"

  defp proxy_tone(%{status: "active"}), do: "emerald"
  defp proxy_tone(%{}), do: "amber"
  defp proxy_tone(nil), do: "rose"

  defp status_label(status), do: humanize(status)
  defp health_label(status), do: humanize(status)

  defp status_tone("active"), do: "emerald"
  defp status_tone("paused"), do: "amber"
  defp status_tone("reauth_required"), do: "rose"
  defp status_tone(_status), do: "zinc"

  defp health_tone("ok"), do: "emerald"
  defp health_tone("unknown"), do: "zinc"
  defp health_tone(_status), do: "rose"

  defp session_file(%{id: id}), do: "#{id}.json"

  defp redact_proxy(nil), do: "-"
  defp redact_proxy(""), do: "-"

  defp redact_proxy(url) do
    case URI.parse(url) do
      %URI{scheme: nil} ->
        url

      %URI{} = uri ->
        host = uri.host || "proxy"
        port = if uri.port, do: ":#{uri.port}", else: ""
        auth = if uri.userinfo, do: "***:***@", else: ""
        "#{uri.scheme}://#{auth}#{host}#{port}"
    end
  rescue
    _ -> url
  end

  defp compact(attrs) do
    attrs
    |> Map.new(fn {key, value} -> {key, value |> to_string() |> String.trim()} end)
    |> Enum.reject(fn {_key, value} -> value == "" end)
    |> Map.new()
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp humanize(nil), do: "-"

  defp humanize(value) do
    value
    |> to_string()
    |> String.replace("_", " ")
    |> String.split(" ", trim: true)
    |> Enum.map_join(" ", &String.capitalize/1)
    |> case do
      "" -> "-"
      humanized -> humanized
    end
  end

  defp primary_button_class(true),
    do:
      "inline-flex min-h-9 items-center justify-center gap-2 rounded-lg bg-zinc-950 px-3 py-2 text-sm font-semibold text-white shadow-sm hover:bg-zinc-800"

  defp primary_button_class(false),
    do:
      "inline-flex min-h-9 cursor-not-allowed items-center justify-center gap-2 rounded-lg bg-zinc-200 px-3 py-2 text-sm font-semibold text-zinc-500 shadow-sm"

  defp secondary_button_class(true),
    do:
      "inline-flex min-h-9 items-center justify-center gap-2 rounded-lg border border-zinc-200 bg-white px-3 py-2 text-sm font-semibold text-zinc-700 shadow-sm hover:bg-zinc-50"

  defp secondary_button_class(false),
    do:
      "inline-flex min-h-9 cursor-not-allowed items-center justify-center gap-2 rounded-lg border border-zinc-200 bg-zinc-100 px-3 py-2 text-sm font-semibold text-zinc-500 shadow-sm"

  defp icon_tone_class("emerald"), do: "bg-emerald-50 text-emerald-700"
  defp icon_tone_class("amber"), do: "bg-amber-50 text-amber-700"
  defp icon_tone_class("rose"), do: "bg-rose-50 text-rose-700"
  defp icon_tone_class(_), do: "bg-zinc-100 text-zinc-600"

  defp pill_class("emerald"), do: "bg-emerald-50 text-emerald-700 ring-1 ring-emerald-200"
  defp pill_class("blue"), do: "bg-blue-50 text-blue-700 ring-1 ring-blue-200"
  defp pill_class("amber"), do: "bg-amber-50 text-amber-800 ring-1 ring-amber-200"
  defp pill_class("rose"), do: "bg-rose-50 text-rose-700 ring-1 ring-rose-200"
  defp pill_class(_), do: "bg-zinc-100 text-zinc-600 ring-1 ring-zinc-200"
end
