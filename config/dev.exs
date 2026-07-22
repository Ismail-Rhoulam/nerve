import Config

# Database credentials are resolved in config/runtime.exs (role split: owner for
# migrations, nerve_app for the running server — nerve_app never bypasses RLS).
config :nerve, Nerve.Repo,
  stacktrace: true,
  show_sensitive_data_on_connection_error: true,
  pool_size: 10

config :nerve, NerveWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4000],
  check_origin: false,
  code_reloader: true,
  debug_errors: true,
  secret_key_base: "dev_only_secret_key_base_at_least_sixty_four_bytes_long_xxxxxxxxxxxxxxxx",
  watchers: [
    esbuild: {Esbuild, :install_and_run, [:nerve, ~w(--sourcemap=inline --watch)]},
    tailwind: {Tailwind, :install_and_run, [:nerve, ~w(--watch)]}
  ]

config :nerve, NerveWeb.Endpoint,
  live_reload: [
    patterns: [
      ~r"priv/static/(?!uploads/).*(js|css|png|jpeg|jpg|gif|svg)$",
      ~r"lib/nerve_web/(controllers|live|components)/.*(ex|heex)$"
    ]
  ]

config :nerve, dev_routes: true

config :logger, :console, format: "[$level] $message\n"
config :phoenix, :stacktrace_depth, 20
config :phoenix, :plug_init_mode, :runtime
config :phoenix_live_view, :debug_heex_annotations, true

# Localhost-only seam endpoints (Python ML sidecar, Node worker pool, proxy gateway).
# scoring_url == pii_gate_url by design: ONE FastAPI sidecar serves both /score/*
# and /gate/screen — keep them pointed at the same process if you relocate it.
config :nerve, :seams,
  scoring_url: "http://127.0.0.1:8001",
  pii_gate_url: "http://127.0.0.1:8001",
  browser_pool_url: "http://127.0.0.1:8002",
  proxy_gateway_url: "http://127.0.0.1:8003"

config :nerve, Nerve.LinkedIn.ProxyControl,
  route_secret: "dev-only-proxy-route-secret",
  providers: %{
    "managed_gateway" => %{
      endpoint_template: "http://{account_id}:{route_key}@127.0.0.1:8003",
      credential_version: 1,
      allow_private: true
    }
  }

# LLM client points at the external API in prod; dev defaults to a deterministic stub.
config :nerve, Nerve.LLM, adapter: Nerve.LLM.StubAdapter
