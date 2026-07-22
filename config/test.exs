import Config

# Tests connect as nerve_app (NOSUPERUSER, NOBYPASSRLS) so the RLS isolation tests
# are meaningful — a superuser or BYPASSRLS role would silently defeat the policy.
# Migrations in the `test` alias run with NERVE_DB_ROLE=owner (see runtime.exs).
config :nerve, Nerve.Repo,
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

config :nerve, NerveWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "test_only_secret_key_base_at_least_sixty_four_bytes_long_xxxxxxxxxxxxxxxx",
  server: false

# Speed up the password hash in tests.
config :bcrypt_elixir, :log_rounds, 1

# Oban must not run jobs during tests.
config :nerve, Oban, testing: :manual

# Don't re-spawn workflow processes at app boot in tests (no checked-out conn yet).
config :nerve, rehydrate_workflows_on_boot: false

config :logger, level: :warning
config :phoenix, :plug_init_mode, :runtime

config :nerve, :seams,
  scoring_url: "http://127.0.0.1:8001",
  pii_gate_url: "http://127.0.0.1:8001",
  browser_pool_url: "http://127.0.0.1:8002",
  proxy_gateway_url: "http://127.0.0.1:8003"

config :nerve, Nerve.LinkedIn.ProxyControl,
  route_secret: "test-only-proxy-route-secret",
  providers: %{
    "managed_gateway" => %{
      endpoint_template: "http://{account_id}:{route_key}@127.0.0.1:8003",
      credential_version: 1,
      allow_private: true
    }
  }

config :nerve, Nerve.LLM, adapter: Nerve.LLM.StubAdapter

# Route the localhost seam HTTP clients through Req.Test stubs in tests, so the
# Elixir suite never needs the Python sidecar running.
config :nerve, Nerve.PIIGate, req_options: [plug: {Req.Test, Nerve.PIIGate}]
config :nerve, Nerve.Scoring.Client, req_options: [plug: {Req.Test, Nerve.Scoring.Client}]
config :nerve, Nerve.BrowserOps, req_options: [plug: {Req.Test, Nerve.BrowserOps}]

config :nerve, Nerve.LinkedIn.SessionClient,
  req_options: [plug: {Req.Test, Nerve.LinkedIn.SessionClient}]

config :nerve, Nerve.Discovery.Client, req_options: [plug: {Req.Test, Nerve.Discovery.Client}]

# Fixed crypto material so HMAC refs are deterministic in tests.
config :nerve, Nerve.Crypto,
  global_tenant_key: "test-global-tenant-hmac-key-do-not-use-in-prod",
  cloak_key: "0000000000000000000000000000000000000000000="
