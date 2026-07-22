defmodule NerveWeb.HandoffsLive do
  use NerveWeb, :live_view
  alias Nerve.{Accounts, Handoffs}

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
    attrs = %{
      name: params["name"],
      description: params["description"],
      examples: split(params["examples"]),
      conditions: %{
        "phrases" => split(params["phrases"]),
        "intents" => split(params["intents"]),
        "categories" => split(params["categories"])
      },
      severity: params["severity"],
      confidence_threshold: float(params["confidence_threshold"]),
      assignee_user_id: params["assignee_user_id"],
      notification_policy: %{
        "in_app" => true,
        "email" => params["email"] == "true"
      }
    }

    result =
      with :ok <- require_admin(socket) do
        case params["id"] do
          id when is_binary(id) and id != "" ->
            Handoffs.update_signal(
              socket.assigns.current_tenant,
              socket.assigns.current_user,
              id,
              attrs
            )

          _ ->
            Handoffs.create_signal(
              socket.assigns.current_tenant,
              socket.assigns.current_user,
              attrs
            )
        end
      end

    case result do
      {:ok, _signal} ->
        {:noreply,
         socket
         |> put_flash(:info, "Handoff signal version saved.")
         |> assign(form: empty_form())
         |> load_all()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: "signal"))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Could not save signal: #{inspect(reason)}")}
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
          "phrases" => Enum.join(List.wrap(signal.conditions["phrases"]), "\n"),
          "intents" => Enum.join(List.wrap(signal.conditions["intents"]), "\n"),
          "categories" => Enum.join(List.wrap(signal.conditions["categories"]), "\n"),
          "severity" => signal.severity,
          "confidence_threshold" => signal.confidence_threshold,
          "assignee_user_id" => signal.assignee_user_id,
          "email" => Map.get(signal.notification_policy, "email", true)
        },
        as: "signal"
      )

    {:noreply, assign(socket, form: form)}
  end

  def handle_event("deactivate", %{"id" => id}, socket) do
    version_signal(socket, id, :deactivate)
  end

  def handle_event("reactivate", %{"id" => id}, socket) do
    version_signal(socket, id, :reactivate)
  end

  def handle_event("reassign", params, socket) do
    result =
      Handoffs.reassign(
        socket.assigns.current_tenant,
        params["case_id"],
        socket.assigns.current_user,
        params["assignee_id"],
        params["reason"] || "operator_reassignment"
      )

    case result do
      {:ok, _case_record} ->
        {:noreply, socket |> put_flash(:info, "Handoff reassigned.") |> load_all()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Could not reassign: #{inspect(reason)}")}
    end
  end

  def handle_event("acknowledge", %{"id" => id}, socket) do
    {:ok, _case_record} =
      Handoffs.acknowledge(socket.assigns.current_tenant, id, socket.assigns.current_user.id)

    {:noreply, load_all(socket)}
  end

  def handle_event("resolve", %{"id" => id, "resolution" => resolution}, socket) do
    {:ok, _result} =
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
        <h2 class="font-semibold">Signal policy</h2>
        <.form id="handoff-signal-form" for={@form} phx-submit="save" class="mt-4 space-y-4">
          <.input field={@form[:id]} type="hidden" />
          <.input field={@form[:name]} label="Signal name" required />
          <.input
            field={@form[:description]}
            type="textarea"
            label="What should trigger this handoff?"
            required
          />
          <.input
            field={@form[:examples]}
            type="textarea"
            label="Examples for semantic classification"
            required
          />
          <.input field={@form[:phrases]} type="textarea" label="Exact phrase rules" />
          <.input
            field={@form[:intents]}
            type="textarea"
            label="Intent rules, one per line"
          />
          <.input
            field={@form[:categories]}
            type="textarea"
            label="Reply categories, one per line"
          />
          <.input
            field={@form[:assignee_user_id]}
            type="select"
            label="Default assignee"
            options={@user_options}
            required
          />
          <.input
            field={@form[:confidence_threshold]}
            type="number"
            step="0.05"
            min="0"
            max="1"
            label="Confidence threshold"
          />
          <.input
            field={@form[:severity]}
            type="select"
            label="Priority"
            options={[{"Normal", "normal"}, {"High", "high"}, {"Urgent", "urgent"}]}
          />
          <.input field={@form[:email]} type="checkbox" label="Email notification" />
          <.button type="submit">Save signal version</.button>
        </.form>
      </section>

      <section class="space-y-3">
        <div :for={row <- @case_rows} class="nerve-panel p-5">
          <div class="flex items-start justify-between gap-3">
            <div>
              <h3 class="font-semibold">{row.signal.name}</h3>
              <p class="text-sm text-zinc-600">
                {row.case.status} · {row.signal.severity} · confidence {row.case.confidence}
              </p>
            </div>
            <span class="rounded-full bg-amber-100 px-2 py-1 text-xs font-semibold text-amber-900">
              v{row.case.signal_version}
            </span>
          </div>

          <p class="mt-3 bg-zinc-50 p-3 text-sm text-zinc-700">{row.case.evidence}</p>
          <div class="mt-3 grid gap-2 text-sm sm:grid-cols-3">
            <span>Age: {row.context.age_minutes} min</span>
            <span>Messages: {length(row.context.messages)}</span>
            <span>Escalated: {if row.context.escalated?, do: "yes", else: "no"}</span>
          </div>

          <div class="mt-4 border-t border-zinc-200 pt-3">
            <h4 class="font-medium">Conversation</h4>
            <p :for={message <- row.context.messages} class="mt-1 text-sm text-zinc-700">
              <strong>{message.direction}</strong>: {message.body}
            </p>

            <h4 class="mt-3 font-medium">Lead intelligence</h4>
            <p :for={fact <- row.context.intelligence} class="mt-1 text-sm text-zinc-700">
              {fact.fact_type} · {fact.source_type} · {fact.source_url || "source unavailable"}
            </p>

            <h4 class="mt-3 font-medium">Notification delivery</h4>
            <p :for={delivery <- row.context.notifications} class="mt-1 text-sm text-zinc-700">
              {delivery.channel}: {delivery.status} ({delivery.attempts} attempts)
            </p>

            <h4 class="mt-3 font-medium">Assignment history</h4>
            <p :for={history <- row.context.assignment_history} class="mt-1 text-sm text-zinc-700">
              {user_label(@users_by_id, history.from_user_id)} to {user_label(
                @users_by_id,
                history.to_user_id
              )} · {history.reason}
            </p>
          </div>

          <form phx-submit="reassign" class="mt-4 flex flex-wrap items-end gap-2">
            <input type="hidden" name="case_id" value={row.case.id} />
            <select name="assignee_id" class="nerve-input" required>
              <option :for={{label, id} <- @user_options} value={id}>{label}</option>
            </select>
            <input name="reason" class="nerve-input" value="operator_reassignment" />
            <.button type="submit">Reassign</.button>
          </form>

          <div class="mt-3 flex flex-wrap gap-2">
            <.button
              :if={row.case.status == "open"}
              phx-click="acknowledge"
              phx-value-id={row.case.id}
            >
              Acknowledge
            </.button>
            <.button
              :for={resolution <- ~w(resume freeze complete)}
              phx-click="resolve"
              phx-value-id={row.case.id}
              phx-value-resolution={resolution}
            >
              {String.capitalize(resolution)}
            </.button>
          </div>
        </div>
        <div :if={@case_rows == []} class="nerve-panel p-5 text-zinc-500">No open handoffs.</div>
      </section>
    </div>

    <section class="mt-6 nerve-panel p-5">
      <h2 class="font-semibold">Signal versions</h2>
      <ul class="mt-3 space-y-2">
        <li :for={signal <- @signals} class="flex items-center justify-between gap-3">
          <span>
            <strong>{signal.name}</strong>
            · v{signal.version} · {signal.severity} · {if signal.active,
              do: "active",
              else: "inactive"}
          </span>
          <span class="flex gap-2">
            <.button :if={signal.active} phx-click="edit" phx-value-id={signal.id}>Edit</.button>
            <.button :if={signal.active} phx-click="deactivate" phx-value-id={signal.id}>
              Deactivate
            </.button>
            <.button :if={!signal.active} phx-click="reactivate" phx-value-id={signal.id}>
              Reactivate
            </.button>
          </span>
        </li>
      </ul>
    </section>
    """
  end

  defp version_signal(socket, id, action) do
    result =
      with :ok <- require_admin(socket) do
        case action do
          :deactivate ->
            Handoffs.deactivate_signal(
              socket.assigns.current_tenant,
              socket.assigns.current_user,
              id
            )

          :reactivate ->
            Handoffs.reactivate_signal(
              socket.assigns.current_tenant,
              socket.assigns.current_user,
              id
            )
        end
      end

    case result do
      {:ok, _version} ->
        {:noreply,
         socket
         |> put_flash(:info, "Handoff signal #{action}d.")
         |> assign(form: empty_form())
         |> load_all()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Could not #{action}: #{inspect(reason)}")}
    end
  end

  defp load_all(socket) do
    tenant = socket.assigns.current_tenant
    users = Accounts.list_users(tenant)
    signals = Handoffs.list_signal_heads(tenant)

    case_rows =
      tenant
      |> Handoffs.list_open(socket.assigns.current_user)
      |> Enum.map(fn case_record ->
        %{
          case: case_record,
          signal: Handoffs.get_signal!(tenant, case_record.handoff_signal_id),
          context: Handoffs.case_context(tenant, case_record)
        }
      end)

    assign(socket,
      signals: signals,
      case_rows: case_rows,
      user_options: Enum.map(users, &{&1.email, &1.id}),
      users_by_id: Map.new(users, &{&1.id, &1.email})
    )
  end

  defp require_admin(socket) do
    if socket.assigns.current_user.role == "admin", do: :ok, else: {:error, :admin_required}
  end

  defp user_label(_users, nil), do: "unassigned"
  defp user_label(users, id), do: Map.get(users, id, id)

  defp split(value),
    do: value |> to_string() |> String.split("\n", trim: true) |> Enum.map(&String.trim/1)

  defp float(value) do
    case Float.parse(to_string(value)) do
      {number, _} -> number
      :error -> 0.8
    end
  end

  defp empty_form do
    to_form(
      %{
        "email" => true,
        "severity" => "normal",
        "confidence_threshold" => 0.8,
        "intents" => "meeting_request\npricing_request",
        "categories" => "buying_intent"
      },
      as: "signal"
    )
  end
end
