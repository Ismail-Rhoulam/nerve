# General application configuration, compiled into the release.
# Runtime / secret-bearing config lives in config/runtime.exs.
import Config

config :nerve,
  ecto_repos: [Nerve.Repo],
  generators: [timestamp_type: :utc_datetime_usec, binary_id: true]

# --- Endpoint ---------------------------------------------------------------
config :nerve, NerveWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: NerveWeb.ErrorHTML, json: NerveWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Nerve.PubSub,
  live_view: [signing_salt: "nerve-lv-salt"]

# --- Oban: durable jobs on Postgres (no external broker) --------------------
# Queue integers are per-node CONCURRENCY limits, not rate caps (OSS Oban has no
# rate limiting). The authoritative per-tenant action cap is the ActionCap GenServer
# (.docs/05); Oban's role is durable scheduling + the never-fire-late window guard.
config :nerve, Oban,
  engine: Oban.Engines.Basic,
  repo: Nerve.Repo,
  queues: [
    browser_actions: 10,
    crm_sync: 5,
    scoring: 5,
    outreach: 5,
    maintenance: 3
  ],
  plugins: [
    {Oban.Plugins.Pruner, max_age: 60 * 60 * 24 * 7},
    # Daily action-cap window reset + warmth recompute cron (.docs/05, .docs/04).
    {
      Oban.Plugins.Cron,
      # Cap reset runs HOURLY (not one UTC tick): the ActionCap rolls on each
      # tenant's LOCAL midnight, so an hourly backstop lands on the right midnight
      # for every timezone (.docs/05, oban-setup-cron-rate-limiting).
      crontab: [
        {"0 * * * *", Nerve.Scheduler.Jobs.ResetDailyCaps},
        {"*/15 * * * *", Nerve.Scoring.Jobs.RecomputeWarmth},
        # Daily, low-volume suspect discovery per active ICP (.docs/06 sourcing).
        {"0 9 * * *", Nerve.Discovery.Jobs.RunDiscovery}
      ]
    }
  ]

# --- Assets -----------------------------------------------------------------
config :esbuild,
  version: "0.23.0",
  nerve: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets --external:/fonts/* --external:/images/*),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

config :tailwind,
  version: "3.4.13",
  nerve: [
    args: ~w(
      --config=tailwind.config.js
      --input=css/app.css
      --output=../priv/static/assets/app.css
    ),
    cd: Path.expand("../assets", __DIR__)
  ]

# --- Misc -------------------------------------------------------------------
config :phoenix, :json_library, Jason
config :elixir, :time_zone_database, Tz.TimeZoneDatabase

# CRM sync defaults to the safe local adapter. runtime.exs switches this to the
# real provider when CRM_PROVIDER=hubspot is configured.
config :nerve, Nerve.CRM,
  provider: "mock",
  adapter: Nerve.CRM.MockAdapter,
  hubspot: [api_base: "https://api.hubapi.com"]

config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id, :tenant_id]

import_config "#{config_env()}.exs"
