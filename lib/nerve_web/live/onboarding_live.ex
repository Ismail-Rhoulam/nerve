defmodule NerveWeb.OnboardingLive do
  @moduledoc """
  Onboarding: the operator defines their ICP — the Fit filters (who) and the signal
  sources (where to find them). This is the input to suspect discovery; saving it
  lets Nerve start sourcing scored suspects from LinkedIn.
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
  def handle_event("save", %{"icp" => p}, socket) do
    tenant = socket.assigns.current_tenant

    attrs = %{
      name: p["name"],
      targeting: %{
        "titles" => to_list(p["titles"]),
        "seniority" => blank_to_nil(p["seniority"]),
        "industries" => to_list(p["industries"]),
        "geos" => to_list(p["geos"]),
        "company_size_bands" => to_list(p["company_size_bands"])
      },
      signals: %{
        "post_urls" => to_list(p["post_urls"]),
        "account_urls" => to_list(p["account_urls"]),
        "topics" => to_list(p["topics"])
      },
      daily_source_cap: parse_int(p["daily_source_cap"], 25)
    }

    case Targeting.create_icp(tenant, attrs) do
      {:ok, _icp} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "ICP saved — Nerve will start finding matching suspects from your signals."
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
        Who to target (fit) and where to find them (signals). Nerve sources suspects from these.
      </:subtitle>
    </.header>

    <.form for={@form} phx-submit="save" class="mt-6 grid gap-6 lg:grid-cols-2">
      <div class="space-y-4">
        <h3 class="text-sm font-semibold text-zinc-700">Who — fit filters</h3>
        <.input field={@form[:name]} label="Campaign name" required />
        <.input
          field={@form[:titles]}
          label="Target titles (comma-separated)"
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
        <.input
          field={@form[:industries]}
          label="Industries (comma-separated)"
          placeholder="SaaS, Fintech"
        />
        <.input field={@form[:geos]} label="Geographies (comma-separated)" placeholder="Spain, UK" />
        <.input
          field={@form[:company_size_bands]}
          label="Company size bands (comma-separated)"
          placeholder="11–50, 51–200"
        />
      </div>

      <div class="space-y-4">
        <h3 class="text-sm font-semibold text-zinc-700">Where — signal sources</h3>
        <p class="text-xs text-zinc-500">
          Nerve harvests people <em>engaging</em> with these — warmer than a cold title list.
        </p>
        <.input
          field={@form[:post_urls]}
          type="textarea"
          rows="2"
          label="Seed post URLs (one per line)"
        />
        <.input
          field={@form[:account_urls]}
          type="textarea"
          rows="2"
          label="Seed account/company URLs (one per line)"
        />
        <.input
          field={@form[:topics]}
          label="Topics / keywords (comma-separated)"
          placeholder="product-led growth, RevOps"
        />
        <.input
          field={@form[:daily_source_cap]}
          type="number"
          label="Max new suspects / day"
          value="25"
        />
        <.button type="submit" class="w-full justify-center">Save ICP &amp; start sourcing</.button>
      </div>
    </.form>

    <div :if={@existing != []} class="mt-8">
      <h3 class="mb-2 text-sm font-semibold text-zinc-700">Active ICPs</h3>
      <ul class="text-sm text-zinc-600">
        <li :for={icp <- @existing} class="border-b border-zinc-100 py-2">
          {icp.name} · cap {icp.daily_source_cap}/day · {source_count(icp)} signal sources
        </li>
      </ul>
    </div>
    """
  end

  defp to_list(nil), do: []

  defp to_list(s) when is_binary(s) do
    s
    |> String.split([",", "\n"], trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(s), do: s

  defp parse_int(s, default) do
    case Integer.parse(to_string(s)) do
      {n, _} -> n
      :error -> default
    end
  end

  defp source_count(icp) do
    s = icp.signals || %{}
    Enum.sum(for k <- ~w(post_urls account_urls topics), do: length(s[k] || []))
  end

  defp error_summary(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, _} -> msg end)
    |> Enum.map(fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
    |> Enum.join("; ")
    |> case do
      "" -> "Could not save ICP."
      s -> s
    end
  end
end
