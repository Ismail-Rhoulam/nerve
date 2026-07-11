defmodule Nerve.MixProject do
  use Mix.Project

  def project do
    [
      app: :nerve,
      version: "0.1.0",
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      # boundary runs FIRST so it validates module references before app code compiles.
      # This is what turns the modular-monolith law (.docs/02) into a build failure.
      compilers: [:boundary] ++ Mix.compilers(),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps()
    ]
  end

  def application do
    [
      mod: {Nerve.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Every dependency below is justified against the architecture laws (CLAUDE.md / .docs/01).
  # No managed services, no second datastore, no external queue/auth. Postgres + Oban + native OTP.
  # The only external runtime inputs are the LLM API and residential proxy IPs (called over HTTP).
  defp deps do
    [
      # --- Web / runtime ---
      {:phoenix, "~> 1.8.0"},
      {:phoenix_ecto, "~> 4.6"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_view, "~> 1.0"},
      {:phoenix_live_dashboard, "~> 0.8"},
      {:bandit, "~> 1.5"},
      {:dns_cluster, "~> 0.1.3"},
      {:gettext, "~> 0.26"},
      {:jason, "~> 1.4"},

      # --- Data plane (single engine: Postgres + TimescaleDB extension) ---
      {:ecto_sql, "~> 3.12"},
      {:postgrex, "~> 0.19"},
      {:cloak, "~> 1.1"},
      {:cloak_ecto, "~> 1.3"},

      # --- Workflow runtime / durable jobs (runs ON Postgres; no external broker) ---
      {:oban, "~> 2.18"},

      # --- Localhost seams (HTTP to Python ML sidecar / Node workers) + LLM API ---
      {:req, "~> 0.5"},

      # --- Auth (self-hosted; no managed auth) ---
      {:bcrypt_elixir, "~> 3.1"},

      # --- Timezone DB for business-hours windows (.docs/05) — pure Elixir, no external service ---
      {:tz, "~> 0.28"},

      # --- Boundary enforcement (the compile-time monolith guard, .docs/02) ---
      {:boundary, "~> 0.10", runtime: false},

      # --- Telemetry / ops ---
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.1"},

      # --- Assets ---
      {:phoenix_live_reload, "~> 1.5", only: :dev},
      {:esbuild, "~> 0.8", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.2", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.1.5",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},

      # --- Test / dev tooling ---
      {:floki, ">= 0.36.0", only: :test},
      # LiveView 1.1+ parses the test DOM with LazyHTML (not Floki); required by LiveViewTest.
      {:lazy_html, ">= 0.1.0", only: :test},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false}
    ]
  end

  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      # The database + the two roles are provisioned by infra (priv/postgres/init or
      # the CI bootstrap), NOT by `mix ecto.create` — the app role has no CREATEDB and
      # never bypasses RLS. Migrations run as the OWNER role (NERVE_DB_ROLE=owner).
      "ecto.setup": ["ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.create", "ecto.setup"],
      # CI invariant gate: a boundary breach or a Plane-A table without forced RLS fails the build.
      "nerve.ci": [
        "compile --warnings-as-errors",
        "format --check-formatted",
        "credo --min-priority high",
        "test"
      ],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["tailwind nerve", "esbuild nerve"],
      "assets.deploy": [
        "tailwind nerve --minify",
        "esbuild nerve --minify",
        "phx.digest"
      ]
    ]
  end
end
