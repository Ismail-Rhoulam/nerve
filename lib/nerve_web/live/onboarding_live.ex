defmodule NerveWeb.OnboardingLive do
  @moduledoc """
  Onboarding: operators define ICP filters and signal sources for suspect discovery.
  """
  use NerveWeb, :live_view

  alias Nerve.Targeting

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Define your ICP")
     |> assign(form: to_form(%{}, as: "icp"))
     |> assign(existing: Targeting.list_active(socket.assigns.current_tenant))}
  end

  @impl true
  def handle_event("save", %{"icp" => params}, socket) do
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
        "topics" => to_list(params["topics"])
      },
      daily_source_cap: parse_int(params["daily_source_cap"], 25)
    }

    case Targeting.create_icp(tenant, attrs) do
      {:ok, _icp} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "ICP saved - Nerve will start finding matching suspects from your signals."
         )
         |> assign(existing: Targeting.list_active(tenant), form: to_form(%{}, as: "icp"))}

      {:error, changeset} ->
        {:noreply,
         socket
         |> put_flash(:error, error_summary(changeset))
         |> assign(form: to_form(changeset, as: "icp"))}
    end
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

    <.form for={@form} phx-submit="save" class="grid gap-6 xl:grid-cols-[1fr_1fr_0.7fr]">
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
        />
        <.input field={@form[:industries]} label="Industries" placeholder="SaaS, Fintech" />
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
          field={@form[:daily_source_cap]}
          type="number"
          label="Max new suspects / day"
          value="25"
        />
        <.button type="submit" class="w-full">
          <.icon name="hero-check" class="size-4" /> Save ICP & start sourcing
        </.button>
      </section>

      <aside class="nerve-panel p-5">
        <p class="nerve-kicker">Active ICPs</p>
        <div
          :if={@existing == []}
          class="mt-4 rounded-lg border border-dashed border-zinc-300 p-4 text-sm text-zinc-500"
        >
          No active ICP yet.
        </div>
        <ul :if={@existing != []} class="mt-4 space-y-3 text-sm">
          <li :for={icp <- @existing} class="rounded-lg border border-zinc-200 bg-zinc-50 p-3">
            <p class="font-semibold text-zinc-950">{icp.name}</p>
            <p class="mt-1 text-xs text-zinc-500">
              cap {icp.daily_source_cap}/day - {source_count(icp)} signal sources
            </p>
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

  defp source_count(icp) do
    signals = icp.signals || %{}
    Enum.sum(for key <- ~w(post_urls account_urls topics), do: length(signals[key] || []))
  end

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
