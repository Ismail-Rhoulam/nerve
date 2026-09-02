import Config

# runtime.exs is executed for EVERY environment at runtime (incl. `mix ecto.migrate`
# and released apps). It is the single place the owner/app DB-role split is resolved.
#
#   - NERVE_DB_ROLE=owner  -> connect with OWNER_DATABASE_URL (DDL: migrations only).
#   - otherwise            -> connect with DATABASE_URL as nerve_app (NOSUPERUSER,
#                             NOBYPASSRLS) so RLS is always enforced at runtime.
#
# This guarantees the running system can never bypass Row-Level Security (.docs/03).

resolve_database_url = fn defaults ->
  case System.get_env("NERVE_DB_ROLE") do
    "owner" ->
      System.get_env("OWNER_DATABASE_URL") || defaults.(:owner)

    _ ->
      System.get_env("DATABASE_URL") || defaults.(:app)
  end
end

# Crypto material: the global tenant key (Plane B tenant_ref) and the Cloak key
# (Plane A PII encryption at rest). Never logged, never crosses into Plane B.
if config_env() != :test do
  config :nerve, Nerve.Crypto,
    global_tenant_key:
      System.get_env("NERVE_GLOBAL_TENANT_KEY") ||
        if(config_env() == :dev,
          do: "dev-global-tenant-hmac-key-not-for-production",
          else: raise("NERVE_GLOBAL_TENANT_KEY is required in production")
        ),
    cloak_key:
      System.get_env("NERVE_CLOAK_KEY") ||
        if(config_env() == :dev,
          do: "0000000000000000000000000000000000000000000=",
          else: raise("NERVE_CLOAK_KEY is required in production (base64-encoded 32 bytes)")
        )
end

if config_env() == :dev do
  config :nerve, Nerve.Repo,
    url:
      resolve_database_url.(fn
        :owner -> "ecto://nerve_owner:nerve_owner_pw@127.0.0.1:5432/nerve_dev"
        :app -> "ecto://nerve_app:nerve_app_pw@127.0.0.1:5432/nerve_dev"
      end),
    show_sensitive_data_on_connection_error: true
end

if config_env() == :test do
  config :nerve, Nerve.Repo,
    url:
      resolve_database_url.(fn
        :owner -> "ecto://nerve_owner:nerve_owner_pw@127.0.0.1:5432/nerve_test"
        :app -> "ecto://nerve_app:nerve_app_pw@127.0.0.1:5432/nerve_test"
      end)
end

if config_env() == :prod do
  email_delivery_url = System.fetch_env!("EMAIL_DELIVERY_URL")
  email_delivery_token = System.fetch_env!("EMAIL_DELIVERY_TOKEN")
  proxy_provider_url_template = System.fetch_env!("PROXY_PROVIDER_URL_TEMPLATE")
  proxy_route_secret = System.fetch_env!("PROXY_ROUTE_SECRET")

  unless String.contains?(proxy_provider_url_template, "{account_id}") and
           String.contains?(proxy_provider_url_template, "{route_key}") do
    raise "PROXY_PROVIDER_URL_TEMPLATE must contain {account_id} and {route_key}"
  end

  config :nerve, Nerve.LinkedIn.ProxyControl,
    route_secret: proxy_route_secret,
    providers: %{
      "managed_gateway" => %{
        endpoint_template: proxy_provider_url_template,
        credential_version: String.to_integer(System.get_env("PROXY_CREDENTIAL_VERSION") || "1"),
        allow_private: false
      }
    }

  config :nerve, :notification_email_adapter, Nerve.Notifications.HTTPEmailAdapter

  config :nerve, Nerve.Notifications.HTTPEmailAdapter,
    url: email_delivery_url,
    token: email_delivery_token

  app_url =
    System.get_env("DATABASE_URL") ||
      raise "DATABASE_URL (nerve_app role) is required in production"

  config :nerve, Nerve.Repo,
    url: resolve_database_url.(fn _ -> app_url end),
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    socket_options: if(System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: [])

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise "SECRET_KEY_BASE is required (generate with `mix phx.gen.secret`)"

  config :nerve,
         :browser_authorization_secret,
         System.get_env("BROWSER_AUTHORIZATION_SECRET") || secret_key_base

  host = System.get_env("PHX_HOST") || "example.com"
  port = String.to_integer(System.get_env("PORT") || "4000")

  config :nerve, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :nerve, NerveWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    # Bind all interfaces INSIDE the container so Caddy (a separate container) can
    # reach it as `app:4000`. The app port is never published — only Caddy publishes
    # 80/443 — so the app stays unreachable off-box (.docs/06).
    http: [ip: {0, 0, 0, 0}, port: port],
    secret_key_base: secret_key_base,
    server: true

  # Seams are localhost-only in production too (single box, or worker box over the
  # internal network — never publicly exposed; only Caddy publishes ports).
  config :nerve, :seams,
    scoring_url: System.get_env("SCORING_URL") || "http://127.0.0.1:8001",
    pii_gate_url: System.get_env("PII_GATE_URL") || "http://127.0.0.1:8001",
    browser_pool_url: System.get_env("BROWSER_POOL_URL") || "http://127.0.0.1:8002",
    # Discovery egresses through a SEPARATE rotating-residential proxy, never the
    # per-user warming IP (.docs/06). It has its own required credential.
    sourcing_proxy_url: System.fetch_env!("SOURCING_PROXY_URL")

  # LLM API — the one external software dependency. Two pipelines, two models
  # (cheap for comments, expensive for messages — .docs/06 cost discipline).
  config :nerve, Nerve.LLM,
    adapter: Nerve.LLM.HTTPAdapter,
    api_base: System.get_env("LLM_API_BASE") || "https://api.anthropic.com",
    api_key: System.fetch_env!("LLM_API_KEY"),
    comment_model: System.get_env("LLM_COMMENT_MODEL") || "claude-haiku-4-5",
    message_model: System.get_env("LLM_MESSAGE_MODEL") || "claude-opus-4-8"
end
