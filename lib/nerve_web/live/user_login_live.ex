defmodule NerveWeb.UserLoginLive do
  use NerveWeb, :live_view

  def render(assigns) do
    ~H"""
    <div class="mx-auto flex min-h-[70vh] max-w-sm flex-col justify-center">
      <.header class="text-center">
        ⚡ Nerve
        <:subtitle>Operator sign in — workspace-scoped (.docs/03).</:subtitle>
      </.header>

      <.form
        for={@form}
        id="login_form"
        action={~p"/login"}
        phx-update="ignore"
        class="mt-6 space-y-4"
      >
        <.input
          field={@form[:workspace]}
          type="text"
          label="Workspace"
          placeholder="leave blank if you have one workspace"
        />
        <.input field={@form[:email]} type="email" label="Email" required />
        <.input field={@form[:password]} type="password" label="Password" required />
        <.button type="submit" phx-disable-with="Signing in..." class="w-full justify-center">
          Sign in
        </.button>
      </.form>
    </div>
    """
  end

  def mount(_params, _session, socket) do
    email = Phoenix.Flash.get(socket.assigns.flash, :email)
    form = to_form(%{"email" => email}, as: "user")
    {:ok, assign(socket, form: form), temporary_assigns: [form: form]}
  end
end
