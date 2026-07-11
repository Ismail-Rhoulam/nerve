defmodule Nerve.Workflows.Supervisor do
  @moduledoc """
  Supervises the prospect-workflow engine: a unique Registry (addressing one process
  per prospect), a DynamicSupervisor (the per-prospect GenServers), and a one-shot
  boot task that re-spawns a process for every active workflow (crash/deploy recovery).
  """
  use Supervisor

  def start_link(init_arg \\ []) do
    Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @impl true
  def init(_init_arg) do
    children = [
      {Registry, keys: :unique, name: Nerve.Workflows.Registry},
      {DynamicSupervisor, strategy: :one_for_one, name: Nerve.Workflows.DynamicSupervisor},
      {Task, &rehydrate/0}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  # Boot-time re-spawn. Guarded so a transient DB hiccup (or the test env, where no
  # connection is checked out at boot) can never crash-loop the supervisor.
  defp rehydrate do
    if Application.get_env(:nerve, :rehydrate_workflows_on_boot, true) do
      try do
        Nerve.Workflows.rehydrate_all()
      rescue
        e ->
          require Logger
          Logger.warning("workflow rehydrate skipped: #{inspect(e)}")
      end
    end

    :ok
  end
end
