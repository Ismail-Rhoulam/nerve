defmodule NerveWeb.OnboardingLive do
  @moduledoc """
  Onboarding: operators define ICP filters and signal sources for suspect discovery.
  """
  use NerveWeb, :live_view

  alias Nerve.{Accounts, Discovery, Targeting}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Define your ICP")
     |> assign(:can_manage_icp, Accounts.can?(socket.assigns.current_user, :manage_prospects))
     |> assign(:discovery_result, nil)
     |> assign(form: to_form(%{}, as: "icp"))
     |> assign(existing: Targeting.list_active(socket.assigns.current_tenant))}
  end

  @impl true
  def handle_event("save", %{"icp" => params}, socket) do
    with :ok <- authorize(socket) do
      save_icp(params, socket)
    else
      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "You do not have permission to update ICP.")}
    end
  end

  @impl true
  def handle_event("run_discovery", %{"id" => id}, socket) do
    with :ok <- authorize(socket) do
      run_discovery(id, socket)
    else
      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "You do not have permission to run discovery.")}
    end
  end

  defp save_icp(params, socket) do
    tenant = socket.assigns.current_tenant

    attrs = %{
      name: params["name"],
      targeting: %{
        "titles" => to_list(params["titles"]),
        "seniority" => blank_to_nil(params["seniority"]),
        "industries" => to_list(params["industries"]),
        "geos" => to_list(params["geos"]),
        "company_size_bands" => to_list(params["company_size_bands"])
      },
      signals: %{
        "post_urls" => to_list(params["post_urls"]),
        "account_urls" => to_list(params["account_urls"]),
        "topics" => to_list(params["topics"]),
        "intent_triggers" => to_list(params["intent_triggers"])
      },
      daily_source_cap: parse_int(params["daily_source_cap"], 25)
    }

    case Targeting.create_icp(tenant, attrs) do
      {:ok, _icp} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "ICP saved - review readiness, then run discovery when the sources look right."
         )
         |> assign(existing: Targeting.list_active(tenant), form: to_form(%{}, as: "icp"))}

      {:error, changeset} ->
        {:noreply,
         socket
         |> put_flash(:error, error_summary(changeset))
         |> assign(form: to_form(changeset, as: "icp"))}
    end
  end

  defp run_discovery(id, socket) do
    tenant = socket.assigns.current_tenant
    icp = Targeting.get_icp!(tenant, id)

    {:ok, summary} = Discovery.run(tenant, icp)

    {:noreply,
     socket
     |> put_flash(:info, discovery_flash(summary))
     |> assign(:discovery_result, Map.put(summary, :icp_name, icp.name))
     |> assign(existing: Targeting.list_active(tenant))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Define your ICP
      <:subtitle>
        Who to target, where to find signals, and how many suspects to source per day.
      </:subtitle>
    </.header>

    <.form
      for={@form}
      id="icp-form"
      phx-submit="save"
      class="grid gap-6 xl:grid-cols-[1fr_1fr_0.7fr]"
    >
      <section class="nerve-panel space-y-4 p-5">
        <div class="flex items-center gap-3">
          <span class="flex size-10 items-center justify-center rounded-lg bg-blue-50 text-blue-700">
            <.icon name="hero-user-group" class="size-5" />
          </span>

          <div>
            <h3 class="font-semibold text-zinc-950">Who</h3>

            <p class="text-sm text-zinc-600">Fit filters for the ideal customer profile.</p>
          </div>
        </div>
        <.input field={@form[:name]} label="Campaign name" required />
        <.input
          field={@form[:titles]}
          label="Target titles"
          placeholder="Head of Growth, VP Marketing, CMO"
        />
        <.input
          field={@form[:seniority]}
          type="select"
          label="Minimum seniority"
          prompt="Any"
          options={[
            {"C-level / owner", "c_level"},
            {"VP", "vp"},
            {"Director", "director"},
            {"Manager", "manager"},
            {"IC", "ic"}
          ]}
        /> <.input field={@form[:industries]} label="Industries" placeholder="SaaS, Fintech" />
        <.input field={@form[:geos]} label="Geographies" placeholder="Spain, UK" />
        <.input
          field={@form[:company_size_bands]}
          label="Company size bands"
          placeholder="11-50, 51-200"
        />
      </section>

      <section class="nerve-panel space-y-4 p-5">
        <div class="flex items-center gap-3">
          <span class="flex size-10 items-center justify-center rounded-lg bg-amber-50 text-amber-700">
            <.icon name="hero-signal" class="size-5" />
          </span>

          <div>
            <h3 class="font-semibold text-zinc-950">Where</h3>

            <p class="text-sm text-zinc-600">Signal sources that reveal warmer prospects.</p>
          </div>
        </div>
        <.input field={@form[:post_urls]} type="textarea" rows="3" label="Seed post URLs" />
        <.input
          field={@form[:account_urls]}
          type="textarea"
          rows="3"
          label="Seed account/company URLs"
        />
        <.input
          field={@form[:topics]}
          label="Topics / keywords"
          placeholder="product-led growth, RevOps"
        />
        <.input
          field={@form[:intent_triggers]}
          label="Intent triggers"
          placeholder="hiring sales, tool migration, funding"
        />
        <.input
          field={@form[:daily_source_cap]}
          type="number"
          label="Max new suspects / day"
          value="25"
        />
        <.button type="submit" disabled={!@can_manage_icp} class="w-full">
          <.icon name="hero-check" class="size-4" /> Save ICP
        </.button>
      </section>

      <aside class="nerve-panel p-5">
        <p class="nerve-kicker">Active ICPs</p>

        <div
          :if={@discovery_result}
          class="mt-4 rounded-lg border border-emerald-200 bg-emerald-50 p-3 text-sm text-emerald-800"
        >
          <p class="font-semibold">{@discovery_result.icp_name}</p>
          <p>
            Imported {@discovery_result.imported}, skipped {@discovery_result.skipped},
            discovered {@discovery_result.discovered}.
          </p>
        </div>

        <div
          :if={@existing == []}
          class="mt-4 rounded-lg border border-dashed border-zinc-300 p-4 text-sm text-zinc-500"
        >
          No active ICP yet.
        </div>

        <ul :if={@existing != []} class="mt-4 space-y-3 text-sm">
          <li :for={icp <- @existing} class="rounded-lg border border-zinc-200 bg-zinc-50 p-3">
            <% readiness = Targeting.readiness(icp) %>
            <% plan = Targeting.sourcing_plan(icp) %>

            <div class="flex items-start justify-between gap-3">
              <div>
                <p class="font-semibold text-zinc-950">{icp.name}</p>

                <p class="mt-1 text-xs text-zinc-500">
                  cap {icp.daily_source_cap}/day - {readiness.source_count} signal sources
                </p>
              </div>

              <.pill tone={readiness_tone(readiness.level)}>
                {readiness.score}% {readiness_label(readiness.level)}
              </.pill>
            </div>

            <div class="mt-3 grid gap-2">
              <div
                :for={row <- plan}
                class="rounded-md border border-zinc-200 bg-white px-3 py-2"
              >
                <p class="font-medium text-zinc-800">{row.label} ({row.count})</p>
                <p class="text-xs text-zinc-500">{row.description}</p>
              </div>
            </div>

            <div :if={readiness.recommendations != []} class="mt-3 text-xs text-zinc-500">
              Next: {Enum.join(readiness.recommendations, ", ")}
            </div>

            <button
              type="button"
              phx-click="run_discovery"
              phx-value-id={icp.id}
              disabled={!@can_manage_icp or not readiness.ready}
              class={[
                "mt-3 inline-flex min-h-9 w-full items-center justify-center gap-2 rounded-lg px-3 py-2 text-sm font-semibold shadow-sm",
                (@can_manage_icp and readiness.ready) && "bg-zinc-950 text-white hover:bg-zinc-800",
                (!@can_manage_icp or not readiness.ready) &&
                  "cursor-not-allowed bg-zinc-200 text-zinc-500"
              ]}
            >
              <.icon name="hero-magnifying-glass" class="size-4" /> Run discovery now
            </button>
          </li>
        </ul>
      </aside>
    </.form>
    """
  end

  defp to_list(nil), do: []

  defp to_list(value) when is_binary(value) do
    value
    |> String.split([",", "\n"], trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp parse_int(value, default) do
    case Integer.parse(to_string(value)) do
      {number, _} -> number
      :error -> default
    end
  end

  defp authorize(socket) do
    if socket.assigns.can_manage_icp,
      do: :ok,
      else: {:error, :unauthorized}
  end

  defp discovery_flash(%{reason: :daily_cap_reached}), do: "Daily discovery cap already reached."

  defp discovery_flash(summary) do
    "Discovery finished - imported #{summary.imported}, skipped #{summary.skipped}."
  end

  defp readiness_label(:strong), do: "strong"
  defp readiness_label(:ready), do: "ready"
  defp readiness_label(:usable), do: "usable"
  defp readiness_label(:needs_work), do: "needs work"

  defp readiness_tone(:strong), do: "emerald"
  defp readiness_tone(:ready), do: "blue"
  defp readiness_tone(:usable), do: "amber"
  defp readiness_tone(_), do: "zinc"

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

  defp pill_class("emerald"), do: "bg-emerald-50 text-emerald-700 ring-1 ring-emerald-200"
  defp pill_class("blue"), do: "bg-blue-50 text-blue-700 ring-1 ring-blue-200"
  defp pill_class("amber"), do: "bg-amber-50 text-amber-800 ring-1 ring-amber-200"
  defp pill_class(_), do: "bg-zinc-100 text-zinc-600 ring-1 ring-zinc-200"

  defp error_summary(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
    |> Enum.map(fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
    |> Enum.join("; ")
    |> case do
      "" -> "Could not save ICP."
      summary -> summary
    end
  end
end
