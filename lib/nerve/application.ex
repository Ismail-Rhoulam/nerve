defmodule Nerve.Application do
  @moduledoc """
  OTP application + root supervision tree.

  The BEAM is Nerve's workflow engine (.docs/01): the long-lived process layers
  (ActionCap, the prospect-workflow DynamicSupervisor, the browser dispatcher) are
  supervised here alongside the web endpoint and Oban. Each is added in its phase;
  the order below is dependency-first (Repo before anything that queries).
  """
  use Application
  use Boundary, top_level?: true, deps: [Nerve, NerveWeb]

  @impl true
  def start(_type, _args) do
    children = [
      NerveWeb.Telemetry,
      # Vault must be up before any PII encrypt/decrypt (.docs/03).
      Nerve.Vault,
      Nerve.Repo,
      {DNSCluster, query: Application.get_env(:nerve, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Nerve.PubSub},
      {Oban, Application.fetch_env!(:nerve, Oban)},
      # --- Safety core (.docs/05): per-tenant action-cap coordinators ----------
      Nerve.Scheduler.Supervisor,
      # --- Prospect workflow engine (.docs/02): one process per active prospect -
      Nerve.Workflows.Supervisor,
      NerveWeb.Endpoint
    ]

    opts = [strategy: :one_for_one, name: Nerve.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @impl true
  def config_change(changed, _new, removed) do
    NerveWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
