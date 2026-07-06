defmodule NerveWeb.UserLoginLive do
  use NerveWeb, :live_view

  def render(assigns) do
    ~H"""
    <div class="flex min-h-screen items-center justify-center bg-zinc-100 px-4 py-10">
      <div class="grid w-full max-w-5xl overflow-hidden rounded-lg border border-zinc-200 bg-white shadow-sm lg:grid-cols-[1fr_0.9fr]">
        <section class="hidden bg-zinc-950 p-8 text-white lg:flex lg:flex-col lg:justify-between">
          <div>
            <div class="flex items-center gap-3">
              <span class="flex size-10 items-center justify-center rounded-lg bg-white text-sm font-black text-zinc-950">
                N
              </span>
              <div>
                <p class="font-semibold">Nerve</p>
                <p class="text-xs text-zinc-400">Intent prospecting platform</p>
              </div>
            </div>
            <div class="mt-16">
              <p class="text-3xl font-semibold leading-tight">
                Lead generation with timing, context, and control.
              </p>
              <p class="mt-4 text-sm leading-6 text-zinc-300">
                Score Fit and Warmth, review drafts, and keep every LinkedIn action human-approved.
              </p>
            </div>
          </div>
          <div class="grid grid-cols-3 gap-3 text-xs text-zinc-300">
            <span class="rounded-lg bg-white/5 px-3 py-2">Fit scoring</span>
            <span class="rounded-lg bg-white/5 px-3 py-2">Warmth signals</span>
            <span class="rounded-lg bg-white/5 px-3 py-2">Approval gate</span>
          </div>
        </section>

        <section class="p-6 sm:p-8">
          <div class="mb-8 lg:hidden">
            <div class="flex items-center gap-3">
              <span class="flex size-10 items-center justify-center rounded-lg bg-zinc-950 text-sm font-black text-white">
                N
              </span>
              <div>
                <p class="font-semibold text-zinc-950">Nerve</p>
                <p class="text-xs text-zinc-500">Intent prospecting platform</p>
              </div>
            </div>
          </div>

          <.header class="mb-6 border-0 pb-0">
            Sign in
            <:subtitle>Workspace-scoped operator access.</:subtitle>
          </.header>

          <.form
            for={@form}
            id="login_form"
            action={~p"/login"}
            phx-update="ignore"
            class="space-y-4"
          >
            <.input
              field={@form[:workspace]}
              type="text"
              label="Workspace"
              placeholder="pilot"
            />
            <.input field={@form[:email]} type="email" label="Email" required />
            <.input field={@form[:password]} type="password" label="Password" required />
            <.button type="submit" phx-disable-with="Signing in..." class="w-full">
              <.icon name="hero-arrow-right-on-rectangle" class="size-4" /> Sign in
            </.button>
          </.form>
        </section>
      </div>
    </div>
    """
  end

  def mount(_params, _session, socket) do
    email = Phoenix.Flash.get(socket.assigns.flash, :email)
    form = to_form(%{"email" => email}, as: "user")
    {:ok, assign(socket, form: form), temporary_assigns: [form: form]}
  end
end
