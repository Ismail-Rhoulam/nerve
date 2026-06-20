defmodule NerveWeb.Telemetry do
  @moduledoc """
  Telemetry supervisor + metric definitions.

  The two shift-manager numbers from .docs/05/06 — **queue depth** and **slot
  utilization** — are first-class metrics here, polled from the BrowserOps pool,
  because they are the single scale-out signal for the whole system.
  """
  use Supervisor
  import Telemetry.Metrics

  def start_link(arg) do
    Supervisor.start_link(__MODULE__, arg, name: __MODULE__)
  end

  @impl true
  def init(_arg) do
    children = [
      {:telemetry_poller, measurements: periodic_measurements(), period: 10_000}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  def metrics do
    [
      # Phoenix / LiveView
      summary("phoenix.endpoint.start.system_time", unit: {:native, :millisecond}),
      summary("phoenix.endpoint.stop.duration", unit: {:native, :millisecond}),
      summary("phoenix.live_view.mount.stop.duration", unit: {:native, :millisecond}),

      # Database
      summary("nerve.repo.query.total_time",
        unit: {:native, :millisecond},
        description: "The sum of the other measurements"
      ),
      summary("nerve.repo.query.query_time", unit: {:native, :millisecond}),
      summary("nerve.repo.query.queue_time", unit: {:native, :millisecond}),

      # --- Nerve safety/capacity signals (.docs/05) ---
      last_value("nerve.browser_pool.queue_depth",
        description: "Actions waiting for a free browser worker slot"
      ),
      last_value("nerve.browser_pool.slot_utilization",
        description: "Percent of browser worker slots currently busy"
      ),
      last_value("nerve.action_cap.daily_remaining",
        tags: [:tenant_ref],
        description: "Remaining daily action budget per tenant (cap 30)"
      ),

      # VM
      summary("vm.memory.total", unit: {:byte, :kilobyte}),
      summary("vm.total_run_queue_lengths.total"),
      summary("vm.total_run_queue_lengths.cpu"),
      summary("vm.total_run_queue_lengths.io")
    ]
  end

  defp periodic_measurements do
    [
      {Nerve.BrowserOps, :emit_pool_telemetry, []}
    ]
  end
end
