defmodule NerveWeb.HandoffsLive do
  use NerveWeb, :live_view
  alias Nerve.Handoffs

  @impl true
  def mount(_params, _session, socket) do
    tenant = socket.assigns.current_tenant

    if connected?(socket),
      do: Phoenix.PubSub.subscribe(Nerve.PubSub, Nerve.Notifications.topic(tenant))

    {:ok, socket |> assign(page_title: "Handoffs", form: empty_form()) |> load_all()}
  end

  @impl true
  def handle_info({:handoff_notification, _payload}, socket), do: {:noreply, load_all(socket)}
  def handle_info({:safety_notification, _payload}, socket), do: {:noreply, load_all(socket)}

  @impl true
  def handle_event("save", %{"signal" => params}, socket) do
    tenant = socket.assigns.current_tenant

    attrs = %{
      name: params["name"],
      description: params["description"],
      examples: split(params["examples"]),
      conditions: %{"phrases" => split(params["examples"])},
      severity: params["severity"],
      confidence_threshold: float(params["confidence_threshold"]),
      assignee_user_id: socket.assigns.current_user.id,
      notification_policy: %{
        "in_app" => true,
        "email" => params["email"] == "true"
      }
    }

    result =
      case params["id"] do
        id when is_binary(id) and id != "" -> Handoffs.update_signal(tenant, id, attrs)
        _ -> Handoffs.create_signal(tenant, attrs)
      end

    case result do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Handoff signal version saved.")
         |> assign(form: empty_form())
         |> load_all()}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: "signal"))}
    end
  end

  def handle_event("edit", %{"id" => id}, socket) do
    signal = Handoffs.get_signal!(socket.assigns.current_tenant, id)

    form =
      to_form(
        %{
          "id" => signal.id,
          "name" => signal.name,
          "description" => signal.description,
          "examples" => Enum.join(signal.examples, "\n"),
          "severity" => signal.severity,
          "confidence_threshold" => signal.confidence_threshold,
          "email" => Map.get(signal.notification_policy, "email", true)
        },
        as: "signal"
      )

    {:noreply, assign(socket, form: form)}
  end

  def handle_event("deactivate", %{"id" => id}, socket) do
    case Handoffs.deactivate_signal(socket.assigns.current_tenant, id) do
      {:ok, _version} ->
        {:noreply,
         socket
         |> put_flash(:info, "Handoff signal deactivated.")
         |> assign(form: empty_form())
         |> load_all()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Could not deactivate: #{inspect(reason)}")}
    end
  end

  def handle_event("acknowledge", %{"id" => id}, socket) do
    {:ok, _} =
      Handoffs.acknowledge(socket.assigns.current_tenant, id, socket.assigns.current_user.id)

    {:noreply, load_all(socket)}
  end

  def handle_event("resolve", %{"id" => id, "resolution" => resolution}, socket) do
    {:ok, _} =
      Handoffs.resolve(
        socket.assigns.current_tenant,
        id,
        socket.assigns.current_user.id,
        resolution
      )

    {:noreply, socket |> put_flash(:info, "Handoff resolved: #{resolution}.") |> load_all()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Handoffs<:subtitle>
        Configured signals atomically stop automation and transfer the conversation.
      </:subtitle>
    </.header>
    <div class="grid gap-6 lg:grid-cols-2">
      <section class="nerve-panel p-5">
        <h2 class="font-semibold">New signal</h2><.form
          id="handoff-signal-form"
          for={@form}
          phx-submit="save"
          class="mt-4 space-y-4"
        >
          <.input field={@form[:id]} type="hidden" />
          <.input field={@form[:name]} label="Signal name" required /><.input
            field={@form[:description]}
            type="textarea"
            label="What should trigger this handoff?"
            required
          /><.input
            field={@form[:examples]}
            type="textarea"
            label="Example phrases, one per line"
            required
          /><.input
            field={@form[:confidence_threshold]}
            type="number"
            step="0.05"
            min="0"
            max="1"
            value="0.8"
            label="Confidence threshold"
          /><.input
            field={@form[:severity]}
            type="select"
            value="normal"
            label="Priority"
            options={[{"Normal", "normal"}, {"High", "high"}, {"Urgent", "urgent"}]}
          /><.input field={@form[:email]} type="checkbox" label="Email notification" />
          <.button type="submit">Save signal version</.button>
        </.form>
      </section>
      <section class="space-y-3">
        <div :for={row <- @case_rows} class="nerve-panel p-5">
          <% case_record = row.case %>
          <div class="flex items-start justify-between gap-3">
            <div>
              <h3 class="font-semibold">{row.signal_name}</h3>
              <p class="text-sm text-zinc-600">
                {case_record.status} · {row.severity} priority · confidence {case_record.confidence}
              </p>
            </div>
            <span class="rounded-full bg-amber-100 px-2 py-1 text-xs font-semibold text-amber-900">
              v{case_record.signal_version}
            </span>
          </div>
          <p class="mt-3 rounded-lg bg-zinc-50 p-3 text-sm text-zinc-700">
            {case_record.evidence}
          </p><div class="mt-3 flex flex-wrap gap-2">
            <.button
              :if={case_record.status == "open"}
              phx-click="acknowledge"
              phx-value-id={case_record.id}
            >Acknowledge</.button><.button
              :for={resolution <- ~w(resume freeze complete)}
              phx-click="resolve"
              phx-value-id={case_record.id}
              phx-value-resolution={resolution}
            >{String.capitalize(resolution)}</.button>
          </div>
        </div><div :if={@case_rows == []} class="nerve-panel p-5 text-zinc-500">
          No open handoffs.
        </div>
      </section>
    </div>
    <section class="mt-6 nerve-panel p-5">
      <h2 class="font-semibold">Active signals</h2><ul class="mt-3 space-y-2">
        <li :for={signal <- @signals} class="flex items-center justify-between gap-3">
          <strong>{signal.name}</strong>
          · v{signal.version} · {signal.severity}
          <span class="flex gap-2">
            <.button phx-click="edit" phx-value-id={signal.id}>Edit</.button>
            <.button phx-click="deactivate" phx-value-id={signal.id}>Deactivate</.button>
          </span>
        </li>
      </ul>
    </section>
    """
  end

  defp load_all(socket) do
    tenant = socket.assigns.current_tenant

    signals = Handoffs.list_active_signals(tenant)
    signal_by_id = Map.new(signals, &{&1.id, &1})

    case_rows =
      tenant
      |> Handoffs.list_open(socket.assigns.current_user.id)
      |> Enum.map(fn case_record ->
        signal = signal_by_id[case_record.handoff_signal_id]

        %{
          case: case_record,
          signal_name: if(signal, do: signal.name, else: "Configured handoff"),
          severity: if(signal, do: signal.severity, else: "normal")
        }
      end)

    assign(socket, signals: signals, case_rows: case_rows)
  end

  defp split(value),
    do: value |> to_string() |> String.split("\n", trim: true) |> Enum.map(&String.trim/1)

  defp float(value) do
    case Float.parse(to_string(value)) do
      {number, _} -> number
      :error -> 0.8
    end
  end

  defp empty_form do
    to_form(%{"email" => true, "severity" => "normal", "confidence_threshold" => 0.8},
      as: "signal"
    )
  end
end
