defmodule NerveWeb.LinkedInAccountsLive do
  @moduledoc "Operator surface for LinkedIn account connection, proxy, health, and quotas."
  use NerveWeb, :live_view

  alias Nerve.{LinkedIn, Scheduler}

  @impl true
  def mount(_params, _session, %{assigns: %{current_user: %{role: "admin"}}} = socket) do
    {:ok,
     socket
     |> assign(page_title: "LinkedIn accounts")
     |> assign(account_form: to_form(%{}, as: "account"))
     |> assign(connection_form: to_form(%{}, as: "connection"))
     |> assign(proxy_providers: LinkedIn.available_proxy_providers())
     |> load_accounts()}
  end

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> put_flash(:error, "Administrator access is required for LinkedIn credentials.")
     |> redirect(to: ~p"/")}
  end

  @impl true
  def handle_event("create", %{"account" => params}, socket) do
    attrs =
      params
      |> compact()
      |> Map.put_new("timezone", socket.assigns.current_tenant.timezone)

    case LinkedIn.create_account(socket.assigns.current_tenant, attrs) do
      {:ok, account} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "LinkedIn account #{account.name} created. Add session and proxy before validation."
         )
         |> assign(account_form: to_form(%{}, as: "account"))
         |> load_accounts()}

      {:error, changeset} ->
        {:noreply, assign(socket, account_form: to_form(changeset, as: "account"))}
    end
  end

  def handle_event("save_connection", %{"_id" => id, "connection" => params}, socket) do
    tenant = socket.assigns.current_tenant
    account = LinkedIn.get_account!(tenant, id)
    attrs = connection_attrs(params)
    provider_ref = compact(params)["provider_ref"]

    if attrs == %{} and is_nil(provider_ref) do
      {:noreply,
       put_flash(
         socket,
         :error,
         "Add a session, proxy provider, profile URL, or timezone before saving."
       )}
    else
      with {:ok, _assignment} <- maybe_provision_proxy(tenant, account.id, provider_ref),
           {:ok, updated} <- LinkedIn.update_connection(tenant, account, attrs) do
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Connection material saved for #{updated.name}. Validate before automation."
         )
         |> load_accounts()}
      else
        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply,
           socket
           |> put_flash(:error, "Could not save connection material.")
           |> assign(connection_form: to_form(changeset, as: "connection"))}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, "Proxy provider rejected: #{humanize(reason)}.")}
      end
    end
  end

  def handle_event("validate", %{"id" => id}, socket) do
    tenant = socket.assigns.current_tenant
    account = LinkedIn.get_account!(tenant, id)

    case LinkedIn.validate_account(tenant, account) do
      {:ok, %{status: "active"}} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Authenticated LinkedIn identity and dedicated proxy egress are verified."
         )
         |> load_accounts()}

      {:ok, updated} ->
        {:noreply,
         socket
         |> put_flash(:error, validation_error(updated))
         |> load_accounts()}

      {:error, changeset} ->
        {:noreply,
         socket
         |> put_flash(:error, "Could not update account: #{inspect(changeset.errors)}")
         |> load_accounts()}
    end
  end

  def handle_event("pause", %{"id" => id}, socket) do
    tenant = socket.assigns.current_tenant

    {:ok, _account} =
      tenant
      |> LinkedIn.get_account!(id)
      |> then(&LinkedIn.pause_account(tenant, &1, "operator_pause"))

    {:noreply, socket |> put_flash(:info, "LinkedIn account paused.") |> load_accounts()}
  end

  def handle_event("require_reauth", %{"id" => id}, socket) do
    tenant = socket.assigns.current_tenant

    {:ok, _account} =
      tenant
      |> LinkedIn.get_account!(id)
      |> then(&LinkedIn.require_reauth(tenant, &1))

    {:noreply,
     socket
     |> put_flash(
       :info,
       "Re-auth required. Paste a fresh Playwright storageState below, save it, then validate."
     )
     |> load_accounts()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      LinkedIn accounts
      <:subtitle>
        Dedicated sessions, stable proxies, health checks, and action budgets for automated warming.
      </:subtitle>
    </.header>

    <section class="mb-6 grid gap-4 sm:grid-cols-2 xl:grid-cols-4">
      <.stat label="Accounts" value={length(@rows)} icon="hero-identification" />
      <.stat label="Active" value={count_status(@rows, "active")} icon="hero-bolt" tone="emerald" />
      <.stat
        label="Paused"
        value={count_status(@rows, "paused")}
        icon="hero-pause-circle"
        tone="amber"
      />
      <.stat label="Re-auth" value={Enum.count(@rows, &needs_reauth?/1)} icon="hero-key" tone="rose" />
    </section>

    <section class="nerve-panel mb-6 p-5">
      <p class="text-xs font-semibold uppercase text-zinc-500">Connect account</p>
      <h2 class="mt-1 text-lg font-semibold text-zinc-950">Register a LinkedIn identity</h2>
      <p class="mt-1 text-sm text-zinc-600">
        Accounts stay paused until a storageState session, dedicated proxy, and dry-run validation pass.
      </p>

      <.form
        id="create-linkedin-account"
        for={@account_form}
        phx-submit="create"
        class="mt-5 grid gap-4 lg:grid-cols-[1fr_1.3fr_1fr_auto]"
      >
        <.input
          field={@account_form[:name]}
          label="Account name"
          placeholder="Founder account"
          required
        />
        <.input
          field={@account_form[:profile_url]}
          label="LinkedIn profile URL"
          placeholder="https://www.linkedin.com/in/..."
        />
        <.input
          field={@account_form[:timezone]}
          label="Timezone"
          value={@current_tenant.timezone}
          required
        />
        <div class="flex items-end">
          <.button type="submit" class="min-h-10 w-full justify-center">
            <.icon name="hero-plus" class="size-4" /> Add
          </.button>
        </div>
      </.form>
    </section>

    <section class="grid gap-5 xl:grid-cols-2">
      <article :for={row <- @rows} id={"linkedin-account-#{row.account.id}"} class="nerve-panel p-5">
        <div class="flex flex-col gap-4 sm:flex-row sm:items-start sm:justify-between">
          <div class="min-w-0">
            <div class="flex flex-wrap items-center gap-2">
              <h2 class="truncate text-lg font-semibold text-zinc-950">{row.account.name}</h2>
              <.pill tone={status_tone(row.account.status)}>{humanize(row.account.status)}</.pill>
              <.pill tone={health_tone(row.account.health_status)}>
                {humanize(row.account.health_status)}
              </.pill>
            </div>
            <p class="mt-1 truncate text-sm text-zinc-500">{row.account.id}</p>
          </div>

          <div class="flex flex-wrap gap-2">
            <.button
              :if={row.account.status != "active"}
              type="button"
              phx-click="validate"
              phx-value-id={row.account.id}
              class="bg-emerald-700 hover:bg-emerald-800"
            >
              <.icon name="hero-shield-check" class="size-4" /> Validate
            </.button>
            <.button
              type="button"
              phx-click="require_reauth"
              phx-value-id={row.account.id}
              class="border border-zinc-200 bg-white text-zinc-700 hover:bg-zinc-50"
            >
              <.icon name="hero-key" class="size-4" /> Require re-auth
            </.button>
            <.button
              :if={row.account.status == "active"}
              type="button"
              phx-click="pause"
              phx-value-id={row.account.id}
              class="border border-zinc-200 bg-white text-zinc-700 hover:bg-zinc-50"
            >
              <.icon name="hero-pause" class="size-4" /> Pause
            </.button>
          </div>
        </div>

        <div class="mt-4 grid gap-3 sm:grid-cols-2">
          <.fact
            label="Session"
            value={configured_label(row.account.session_state)}
            icon="hero-circle-stack"
          />
          <.fact label="Proxy" value={proxy_label(row.assignment)} icon="hero-globe-alt" />
          <.fact label="Timezone" value={row.account.timezone} icon="hero-clock" />
          <.fact label="Locale" value={row.account.locale} icon="hero-language" />
          <.fact label="Daily left" value={row.daily_remaining} icon="hero-bolt" />
        </div>

        <form
          id={"connection-form-#{row.account.id}"}
          phx-submit="save_connection"
          class="mt-4 rounded-lg border border-zinc-200 bg-zinc-50 p-4"
        >
          <input type="hidden" name="_id" value={row.account.id} />
          <p class="text-xs font-semibold uppercase text-zinc-500">Connection material</p>
          <div class="mt-3 grid gap-4">
            <.input
              name="connection[profile_url]"
              value=""
              label="Profile URL"
              placeholder={row.account.profile_url || "https://www.linkedin.com/in/..."}
            />
            <.input
              name="connection[provider_ref]"
              value={row.assignment && row.assignment.provider_ref}
              type="select"
              label="Managed proxy provider"
              prompt="Select an allowlisted provider"
              options={@proxy_providers}
            />
            <.input
              name="connection[session_state]"
              value=""
              type="textarea"
              label="Playwright storageState JSON"
              placeholder={session_placeholder(row.account)}
              rows="4"
            />
            <.input
              name="connection[locale]"
              value=""
              label="Browser locale"
              placeholder={row.account.locale}
            />
            <.input
              name="connection[timezone]"
              value=""
              label="Timezone"
              placeholder={row.account.timezone || @current_tenant.timezone}
            />
          </div>
          <div class="mt-4 flex justify-end">
            <.button type="submit">
              <.icon name="hero-check" class="size-4" /> Save connection
            </.button>
          </div>
        </form>

        <div
          :if={row.account.pause_reason}
          class="mt-3 rounded-lg border border-amber-200 bg-amber-50 p-3 text-sm text-amber-900"
        >
          <span class="font-semibold">Paused reason:</span> {humanize(row.account.pause_reason)}
        </div>
      </article>
    </section>
    """
  end

  defp load_accounts(socket) do
    tenant = socket.assigns.current_tenant

    rows =
      tenant
      |> LinkedIn.list_accounts()
      |> Enum.map(fn account ->
        %{
          account: account,
          assignment: LinkedIn.proxy_assignment(tenant, account),
          daily_remaining: Scheduler.daily_remaining(tenant.id, account.id)
        }
      end)

    assign(socket, rows: rows)
  end

  defp connection_attrs(params) do
    params
    |> compact()
    |> Map.take(["profile_url", "session_state", "locale", "timezone"])
  end

  defp maybe_provision_proxy(_tenant, _account_id, nil), do: {:ok, nil}

  defp maybe_provision_proxy(tenant, account_id, provider_ref),
    do: LinkedIn.provision_proxy(tenant, account_id, provider_ref)

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :icon, :string, required: true
  attr :tone, :string, default: "zinc"

  defp stat(assigns) do
    ~H"""
    <div class="nerve-panel p-4">
      <div class="flex items-center justify-between gap-3">
        <div class="min-w-0">
          <p class="text-xs font-semibold uppercase text-zinc-500">{@label}</p>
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

  defp needs_reauth?(%{account: account}) do
    account.pause_reason in [
      "reauth_required",
      "session_challenged",
      "session_restricted",
      "session_unhealthy"
    ] or
      account.health_status in ["challenged", "restricted", "unhealthy"]
  end

  defp configured_label(nil), do: "Missing"
  defp configured_label(""), do: "Missing"
  defp configured_label(_), do: "Configured"

  defp proxy_label(nil), do: "Missing"
  defp proxy_label(assignment), do: assignment.provider_ref

  defp session_placeholder(%{session_state: nil}), do: ~s({"cookies":[],"origins":[]})
  defp session_placeholder(%{session_state: ""}), do: ~s({"cookies":[],"origins":[]})

  defp session_placeholder(_account),
    do: "Configured; paste a new storageState JSON to replace it"

  defp validation_error(%{pause_reason: reason}) when is_binary(reason),
    do: "Validation failed: #{humanize(reason)}."

  defp validation_error(_account), do: "Validation failed; automation remains paused."

  defp status_tone("active"), do: "emerald"
  defp status_tone("paused"), do: "amber"
  defp status_tone("disconnected"), do: "rose"
  defp status_tone(_), do: "zinc"

  defp health_tone("healthy"), do: "emerald"
  defp health_tone("unknown"), do: "zinc"
  defp health_tone(_), do: "rose"

  defp compact(attrs) do
    attrs
    |> Map.new(fn {key, value} -> {key, value |> to_string() |> String.trim()} end)
    |> Enum.reject(fn {_key, value} -> value == "" end)
    |> Map.new()
  end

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

  defp icon_tone_class("emerald"), do: "bg-emerald-50 text-emerald-700"
  defp icon_tone_class("amber"), do: "bg-amber-50 text-amber-700"
  defp icon_tone_class("rose"), do: "bg-rose-50 text-rose-700"
  defp icon_tone_class(_), do: "bg-zinc-100 text-zinc-600"

  defp pill_class("emerald"), do: "bg-emerald-50 text-emerald-700 ring-1 ring-emerald-200"
  defp pill_class("amber"), do: "bg-amber-50 text-amber-800 ring-1 ring-amber-200"
  defp pill_class("rose"), do: "bg-rose-50 text-rose-700 ring-1 ring-rose-200"
  defp pill_class(_), do: "bg-zinc-100 text-zinc-600 ring-1 ring-zinc-200"
end
