defmodule NerveWeb do
  @moduledoc """
  The web boundary. Web → core is allowed; core → web is a compile error, so
  contexts stay UI-agnostic (skill `nerve-context-boundaries`). The LiveView
  approval queue and the pilot operations surface live here.
  """
  # Web depends on `Nerve` (which exports the contexts). Web → core is allowed;
  # core → web is a compile error, so contexts stay UI-agnostic.
  use Boundary, deps: [Nerve], exports: [Endpoint, Telemetry]

  def static_paths, do: ~w(assets fonts images favicon.ico robots.txt)

  def router do
    quote do
      use Phoenix.Router, helpers: false

      import Plug.Conn
      import Phoenix.Controller
      import Phoenix.LiveView.Router
    end
  end

  def channel do
    quote do
      use Phoenix.Channel
    end
  end

  def controller do
    quote do
      use Phoenix.Controller,
        formats: [:html, :json],
        layouts: [html: NerveWeb.Layouts]

      import Plug.Conn
      use Gettext, backend: NerveWeb.Gettext

      unquote(verified_routes())
    end
  end

  def live_view do
    quote do
      use Phoenix.LiveView, layout: {NerveWeb.Layouts, :app}

      unquote(html_helpers())
    end
  end

  def live_component do
    quote do
      use Phoenix.LiveComponent

      unquote(html_helpers())
    end
  end

  def html do
    quote do
      use Phoenix.Component

      import Phoenix.Controller, only: [get_csrf_token: 0, view_module: 1, view_template: 1]

      unquote(html_helpers())
    end
  end

  defp html_helpers do
    quote do
      import NerveWeb.CoreComponents
      use Gettext, backend: NerveWeb.Gettext

      alias Phoenix.LiveView.JS

      unquote(verified_routes())
    end
  end

  def verified_routes do
    quote do
      use Phoenix.VerifiedRoutes,
        endpoint: NerveWeb.Endpoint,
        router: NerveWeb.Router,
        statics: NerveWeb.static_paths()
    end
  end

  @doc """
  Dispatch to the appropriate controller/live_view/etc. based on the atom passed.
  Usage: `use NerveWeb, :controller`.
  """
  defmacro __using__(which) when is_atom(which) do
    apply(__MODULE__, which, [])
  end
end
