defmodule NerveWeb.Router do
  use NerveWeb, :router

  import NerveWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {NerveWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_user
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  # --- Public (unauthenticated) ---------------------------------------------
  scope "/", NerveWeb do
    pipe_through [:browser, :redirect_if_user_is_authenticated]

    live_session :redirect_if_user_is_authenticated,
      on_mount: [{NerveWeb.UserAuth, :redirect_if_user_is_authenticated}] do
      live "/login", UserLoginLive, :new
    end

    post "/login", UserSessionController, :create
  end

  scope "/internal", NerveWeb do
    pipe_through [:api]
    post "/browser/authorize", MutationAuthorizationController, :authorize
  end

  # --- Authenticated operator surface (pilot ops + approval queue) -----------
  scope "/", NerveWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [{NerveWeb.UserAuth, :ensure_authenticated}] do
      live "/", DashboardLive, :index
      live "/onboarding", OnboardingLive, :new
      live "/queue", ActionQueueLive, :index
      live "/log", EventLogLive, :index
      live "/approvals", ApprovalQueueLive, :index
      live "/prospects", ProspectsLive, :index
      live "/prospects/:id", ProspectLive, :show
      live "/linkedin", LinkedInAccountsLive, :index
      live "/linkedin-accounts", LinkedInAccountsLive, :index
      live "/campaigns", CampaignsLive, :index
      live "/handoffs", HandoffsLive, :index
    end
  end

  scope "/", NerveWeb do
    pipe_through [:browser]
    delete "/logout", UserSessionController, :delete
  end

  # --- Dev-only tooling ------------------------------------------------------
  if Application.compile_env(:nerve, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser
      live_dashboard "/dashboard", metrics: NerveWeb.Telemetry
    end
  end
end
