import Config

# Static asset cache busting in production; secrets come from runtime.exs.
config :nerve, NerveWeb.Endpoint, cache_static_manifest: "priv/static/cache_manifest.json"

# Do not print debug messages in production.
config :logger, level: :info

# LLM client uses the real external API adapter in production (the only external
# software dependency besides residential proxies — .docs/01).
config :nerve, Nerve.LLM, adapter: Nerve.LLM.HTTPAdapter
