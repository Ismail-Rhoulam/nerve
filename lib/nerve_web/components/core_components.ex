defmodule NerveWeb.CoreComponents do
  @moduledoc """
  Core UI components used across the operator surface and the approval queue.
  Trimmed to what Nerve actually renders; Tailwind-styled, dependency-light.
  """
  use Phoenix.Component
  use Gettext, backend: NerveWeb.Gettext

  alias Phoenix.LiveView.JS

  @doc "Renders flash notices."
  attr :flash, :map, default: %{}
  attr :id, :string, default: "flash-group"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} /> <.flash kind={:error} flash={@flash} />
    </div>
    """
  end

  attr :id, :string, default: nil
  attr :flash, :map, default: %{}
  attr :kind, :atom, values: [:info, :error]
  attr :rest, :global
  slot :inner_block

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> JS.hide(to: "##{@id}")}
      role="alert"
      class={[
        "fixed top-2 right-2 z-50 mr-2 w-80 rounded-lg p-3 text-sm shadow-md ring-1",
        @kind == :info && "bg-emerald-50 text-emerald-800 ring-emerald-200",
        @kind == :error && "bg-rose-50 text-rose-900 ring-rose-200"
      ]}
      {@rest}
    >
      <p class="font-medium">{msg}</p>
    </div>
    """
  end

  slot :inner_block, required: true
  attr :type, :string, default: nil
  attr :class, :string, default: nil
  attr :rest, :global, include: ~w(disabled form name value phx-click phx-disable-with)

  def button(assigns) do
    ~H"""
    <button
      type={@type}
      class={[
        "inline-flex min-h-9 items-center justify-center gap-2 rounded-lg bg-zinc-950 px-3 py-2 text-sm font-semibold text-white shadow-sm",
        "hover:bg-zinc-800 focus:outline-none focus:ring-2 focus:ring-zinc-950 focus:ring-offset-2 disabled:cursor-not-allowed disabled:opacity-50",
        @class
      ]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :value, :any
  attr :type, :string, default: "text"
  attr :field, Phoenix.HTML.FormField
  attr :errors, :list, default: []
  attr :checked, :boolean
  attr :prompt, :string, default: nil
  attr :options, :list, default: []
  attr :multiple, :boolean, default: false

  attr :rest, :global,
    include: ~w(autocomplete disabled min max readonly required rows step placeholder)

  slot :inner_block

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(field.errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Phoenix.HTML.Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <div>
      <label class="flex items-center gap-2 text-sm text-zinc-700">
        <input type="hidden" name={@name} value="false" />
        <input type="checkbox" id={@id} name={@name} value="true" checked={@checked} {@rest} /> {@label}
      </label>

      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <div>
      <.label for={@id}>{@label}</.label>

      <select
        id={@id}
        name={@name}
        class="mt-1 block w-full rounded-lg border border-zinc-300 bg-white px-3 py-2 text-sm shadow-sm outline-none focus:border-zinc-500 focus:ring-2 focus:ring-zinc-200"
        multiple={@multiple}
        {@rest}
      >
        <option :if={@prompt} value="">{@prompt}</option>
        {Phoenix.HTML.Form.options_for_select(@options, @value)}
      </select>

      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <div>
      <.label for={@id}>{@label}</.label>
      <textarea
        id={@id}
        name={@name}
        class={[
          "mt-1 block w-full rounded-lg border bg-white px-3 py-2 text-sm leading-6 shadow-sm outline-none focus:ring-2",
          @errors == [] && "border-zinc-300 focus:border-zinc-500 focus:ring-zinc-200",
          @errors != [] && "border-rose-400 focus:border-rose-500 focus:ring-rose-100"
        ]}
        {@rest}
      >{Phoenix.HTML.Form.normalize_value("textarea", @value)}</textarea>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(assigns) do
    ~H"""
    <div>
      <.label for={@id}>{@label}</.label>

      <input
        type={@type}
        name={@name}
        id={@id}
        value={Phoenix.HTML.Form.normalize_value(@type, @value)}
        class={[
          "mt-1 block w-full rounded-lg border bg-white px-3 py-2 text-sm shadow-sm outline-none focus:ring-2",
          @errors == [] && "border-zinc-300 focus:border-zinc-500 focus:ring-zinc-200",
          @errors != [] && "border-rose-400 focus:border-rose-500 focus:ring-rose-100"
        ]}
        {@rest}
      />
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  attr :for, :string, default: nil
  slot :inner_block, required: true

  def label(assigns) do
    ~H"""
    <label for={@for} class="block text-sm font-medium text-zinc-700">{render_slot(@inner_block)}</label>
    """
  end

  slot :inner_block, required: true

  def error(assigns) do
    ~H"""
    <p class="mt-1 flex gap-1 text-sm text-rose-600">{render_slot(@inner_block)}</p>
    """
  end

  attr :class, :string, default: nil
  slot :inner_block, required: true
  slot :subtitle
  slot :actions

  def header(assigns) do
    ~H"""
    <header class={[
      "mb-5 flex flex-col gap-4 border-b border-zinc-200 pb-5 sm:flex-row sm:items-end sm:justify-between",
      @class
    ]}>
      <div class="min-w-0">
        <h1 class="text-2xl font-semibold tracking-normal text-zinc-950">
          {render_slot(@inner_block)}
        </h1>
        <p :if={@subtitle != []} class="mt-1 text-sm leading-6 text-zinc-600">
          {render_slot(@subtitle)}
        </p>
      </div>
      <div class="flex flex-wrap gap-2">{render_slot(@actions)}</div>
    </header>
    """
  end

  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :row_id, :any, default: nil
  attr :row_click, :any, default: nil
  attr :row_item, :any, default: &Function.identity/1

  slot :col, required: true do
    attr :label, :string
  end

  def table(assigns) do
    assigns =
      with %{rows: %Phoenix.LiveView.LiveStream{}} <- assigns do
        assign(assigns, row_id: assigns.row_id || fn {id, _item} -> id end)
      end

    ~H"""
    <div class="overflow-hidden rounded-lg border border-zinc-200 bg-white shadow-sm">
      <div class="overflow-x-auto">
        <table id={@id} class="w-full min-w-full text-left text-sm">
          <thead class="border-b border-zinc-200 bg-zinc-50 text-xs uppercase text-zinc-500">
            <tr>
              <th :for={col <- @col} class="whitespace-nowrap px-4 py-3 font-semibold">
                {col[:label]}
              </th>
            </tr>
          </thead>
          <tbody
            id={"#{@id}-body"}
            phx-update={match?(%Phoenix.LiveView.LiveStream{}, @rows) && "stream"}
            class="divide-y divide-zinc-100"
          >
            <tr
              :for={row <- @rows}
              id={@row_id && @row_id.(row)}
              class="bg-white transition hover:bg-zinc-50"
            >
              <td
                :for={col <- @col}
                phx-click={@row_click && @row_click.(row)}
                class={["px-4 py-3 align-top text-zinc-700", @row_click && "cursor-pointer"]}
              >
                {render_slot(col, @row_item.(row))}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    """
  end

  attr :navigate, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true

  def nav_link(assigns) do
    ~H"""
    <.link
      navigate={@navigate}
      class="flex items-center gap-3 rounded-lg px-3 py-2.5 font-medium text-zinc-300 transition hover:bg-white/10 hover:text-white"
    >
      <.icon name={@icon} class="size-5 text-zinc-400" />
      <span>{@label}</span>
    </.link>
    """
  end

  attr :navigate, :string, required: true
  attr :label, :string, required: true

  def mobile_nav(assigns) do
    ~H"""
    <.link
      navigate={@navigate}
      class="whitespace-nowrap rounded-lg border border-zinc-200 bg-white px-3 py-1.5 font-medium text-zinc-700 shadow-sm"
    >
      {@label}
    </.link>
    """
  end

  attr :name, :string, required: true
  attr :class, :string, default: "size-4"

  def icon(%{name: "hero-" <> _} = assigns) do
    ~H"""
    <span class={[@name, @class]} />
    """
  end

  @doc "Translates a changeset error tuple using the gettext backend."
  def translate_error({msg, opts}) do
    if count = opts[:count] do
      Gettext.dngettext(NerveWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(NerveWeb.Gettext, "errors", msg, opts)
    end
  end

  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end
end
