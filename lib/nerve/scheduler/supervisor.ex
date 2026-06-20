defmodule Nerve.Scheduler.Supervisor do
  @moduledoc """
  Supervises the per-tenant ActionCap coordinators: a unique Registry (addressing)
  and a DynamicSupervisor (one ActionCap process per tenant, started on demand).
  """
  use Supervisor

  def start_link(init_arg \\ []) do
    Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @impl true
  def init(_init_arg) do
    children = [
      {Registry, keys: :unique, name: Nerve.Scheduler.Registry},
      {DynamicSupervisor, strategy: :one_for_one, name: Nerve.Scheduler.DynamicSupervisor}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
