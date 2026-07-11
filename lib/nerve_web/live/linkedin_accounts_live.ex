defmodule NerveWeb.LinkedInAccountsLive do
  use NerveWeb, :live_view
  alias Nerve.{LinkedIn, Scheduler}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "LinkedIn accounts", form: to_form(%{}, as: "account"))
     |> load_accounts()}
  end

  @impl true
  def handle_event("save", %{"account" => params}, socket) do
    tenant = socket.assigns.current_tenant

    attrs = %{
      name: params["name"],
      profile_url: params["profile_url"],
      session_state: params["session_state"],
      proxy_url: params["proxy_url"],
      timezone: params["timezone"],
      status: "paused",
      health_status: "unknown"
    }

    case LinkedIn.create_account(tenant, attrs) do
      {:ok, _account} ->
        {:noreply,
         socket
         |> put_flash(:info, "Account saved. Validate it before automation.")
         |> assign(form: to_form(%{}, as: "account"))
         |> load_accounts()}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: "account"))}
    end
  end

  def handle_event("validate", %{"id" => id}, socket) do
    tenant = socket.assigns.current_tenant
    account = LinkedIn.get_account!(tenant, id)

    case LinkedIn.validate_account(tenant, account) do
      {:ok, %{status: "active"}} ->
        {:noreply,
         socket |> put_flash(:info, "LinkedIn session and proxy are healthy.") |> load_accounts()}

      {:ok, _account} ->
        {:noreply,
         socket
         |> put_flash(:error, "Validation failed; automation remains paused.")
         |> load_accounts()}

      {:error, changeset} ->
        {:noreply,
         put_flash(socket, :error, "Could not update account: #{inspect(changeset.errors)}")}
    end
  end

  def handle_event("pause", %{"id" => id}, socket) do
    tenant = socket.assigns.current_tenant

    {:ok, _} =
      tenant
      |> LinkedIn.get_account!(id)
      |> then(&LinkedIn.pause_account(tenant, &1, "operator_pause"))

    {:noreply, socket |> put_flash(:info, "Account paused.") |> load_accounts()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      LinkedIn accounts<:subtitle>
        Each account has its own session, proxy, health, warm-up, and action budget.
      </:subtitle>
    </.header>
    <div class="grid gap-6 lg:grid-cols-2">
      <section class="nerve-panel p-5">
        <h2 class="font-semibold">Connect an account</h2>
        <.form for={@form} phx-submit="save" class="mt-4 space-y-4">
          <.input field={@form[:name]} label="Account name" required />
          <.input field={@form[:profile_url]} label="LinkedIn profile URL" required />
          <.input field={@form[:timezone]} label="IANA timezone" value="Etc/UTC" required />
          <.input field={@form[:proxy_url]} type="password" label="Dedicated proxy URL" required />
          <.input
            field={@form[:session_state]}
            type="textarea"
            label="Encrypted-at-rest Playwright storageState JSON"
            required
          />
          <.button type="submit">Save account</.button>
        </.form>
      </section>
      <section class="space-y-3">
        <div :for={row <- @account_rows} class="nerve-panel p-5">
          <% account = row.account %>
          <div class="flex items-start justify-between gap-4">
            <div>
              <h3 class="font-semibold">{account.name}</h3><p class="text-sm text-zinc-600">
                {account.status} · {account.health_status} · {account.timezone}
              </p>
              <p class="mt-1 text-sm font-medium text-zinc-700">
                {row.daily_remaining} actions remaining today
              </p>
            </div>
            <div class="flex gap-2">
              <.button :if={account.status != "active"} phx-click="validate" phx-value-id={account.id}>Validate</.button>
              <.button :if={account.status == "active"} phx-click="pause" phx-value-id={account.id}>Pause</.button>
            </div>
          </div>
          <p :if={account.pause_reason} class="mt-2 text-sm text-rose-700">{account.pause_reason}</p>
        </div>
      </section>
    </div>
    """
  end

  defp load_accounts(socket) do
    tenant = socket.assigns.current_tenant

    rows =
      tenant
      |> LinkedIn.list_accounts()
      |> Enum.map(fn account ->
        %{account: account, daily_remaining: Scheduler.daily_remaining(tenant.id, account.id)}
      end)

    assign(socket, account_rows: rows)
  end
end
