defmodule NerveWeb.CampaignsLive do
  use NerveWeb, :live_view
  alias Nerve.{Campaigns, LinkedIn, Targeting}

  @impl true
  def mount(_params, _session, socket) do
    tenant = socket.assigns.current_tenant

    {:ok,
     socket
     |> assign(
       page_title: "Campaigns",
       form: to_form(%{}, as: "campaign"),
       accounts: LinkedIn.list_accounts(tenant),
       icps: Targeting.list_active(tenant)
     )
     |> load_campaigns()}
  end

  @impl true
  def handle_event("save", %{"campaign" => params}, socket) do
    tenant = socket.assigns.current_tenant

    attrs = %{
      name: params["name"],
      linkedin_account_id: params["linkedin_account_id"],
      icp_id: blank(params["icp_id"]),
      offer: params["offer"],
      voice: params["voice"],
      cta: params["cta"],
      automation_policy: params["automation_policy"],
      max_followups: integer(params["max_followups"], 2),
      followup_interval_days: integer(params["followup_interval_days"], 3)
    }

    case Campaigns.create_campaign(tenant, attrs) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Campaign saved as draft.")
         |> assign(form: to_form(%{}, as: "campaign"))
         |> load_campaigns()}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: "campaign"))}
    end
  end

  def handle_event("activate", %{"id" => id}, socket) do
    tenant = socket.assigns.current_tenant
    campaign = Campaigns.get_campaign!(tenant, id)
    account = LinkedIn.get_account!(tenant, campaign.linkedin_account_id)

    if account.status == "active" and account.health_status == "healthy" do
      {:ok, _} = Campaigns.update_campaign(tenant, campaign, %{status: "active"})
      {:noreply, socket |> put_flash(:info, "Campaign activated.") |> load_campaigns()}
    else
      {:noreply, put_flash(socket, :error, "Validate the LinkedIn account before activation.")}
    end
  end

  def handle_event("pause", %{"id" => id}, socket) do
    tenant = socket.assigns.current_tenant

    {:ok, _} =
      Campaigns.update_campaign(tenant, Campaigns.get_campaign!(tenant, id), %{status: "paused"})

    {:noreply, socket |> put_flash(:info, "Campaign paused.") |> load_campaigns()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Campaigns<:subtitle>
        Activation authorizes eligible automated actions; review-required remains optional.
      </:subtitle>
    </.header>
    <div class="grid gap-6 lg:grid-cols-2">
      <section class="nerve-panel p-5">
        <.form id="campaign-form" for={@form} phx-submit="save" class="space-y-4">
          <.input field={@form[:name]} label="Campaign name" required />
          <.input
            field={@form[:linkedin_account_id]}
            type="select"
            label="LinkedIn account"
            prompt="Select"
            options={Enum.map(@accounts, &{&1.name, &1.id})}
            required
          />
          <.input
            field={@form[:icp_id]}
            type="select"
            label="ICP"
            prompt="Select"
            options={Enum.map(@icps, &{"#{&1.name} v#{&1.version}", &1.id})}
          />
          <.input field={@form[:offer]} type="textarea" label="Offer" required />
          <.input field={@form[:voice]} label="Voice" required />
          <.input field={@form[:cta]} label="Call to action" required />
          <.input
            field={@form[:automation_policy]}
            type="select"
            label="Dispatch policy"
            options={[{"Automatic", "automatic"}, {"Review every message", "review_required"}]}
            value="automatic"
          />
          <div class="grid grid-cols-2 gap-3">
            <.input field={@form[:max_followups]} type="number" label="Max follow-ups" value="2" /><.input
              field={@form[:followup_interval_days]}
              type="number"
              label="Follow-up days"
              value="3"
            />
          </div>
          <.button type="submit">Save draft</.button>
        </.form>
      </section>
      <section class="space-y-3">
        <div :for={campaign <- @campaigns} class="nerve-panel p-5">
          <h3 class="font-semibold">{campaign.name}</h3><p class="text-sm text-zinc-600">
            {campaign.status} · {campaign.automation_policy}
          </p>
          <div class="mt-3 flex gap-2">
            <.button :if={campaign.status != "active"} phx-click="activate" phx-value-id={campaign.id}>Activate</.button><.button
              :if={campaign.status == "active"}
              phx-click="pause"
              phx-value-id={campaign.id}
            >Pause</.button>
          </div>
        </div>
      </section>
    </div>
    """
  end

  defp load_campaigns(socket),
    do: assign(socket, campaigns: Campaigns.list_campaigns(socket.assigns.current_tenant))

  defp blank(""), do: nil
  defp blank(value), do: value

  defp integer(value, default) do
    case Integer.parse(to_string(value)) do
      {number, _} -> number
      :error -> default
    end
  end
end
