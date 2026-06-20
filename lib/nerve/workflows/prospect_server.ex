defmodule Nerve.Workflows.ProspectServer do
  @moduledoc """
  One supervised process per active prospect (.docs/02). It is the live presence of
  the prospect in the engine: it subscribes to the tenant's approval topic and, when
  this prospect's pending message draft is approved, resumes the (paused) workflow.
  Durable scheduling lives in Oban; this process holds no Process timers. Crashes are
  recovered by the supervisor + DB rehydration.
  """
  use GenServer, restart: :transient

  alias Nerve.{Tenancy, Outreach, Workflows}

  def child_spec({tenant_id, prospect_id}) do
    %{
      id: {__MODULE__, prospect_id},
      start: {__MODULE__, :start_link, [{tenant_id, prospect_id}]},
      restart: :transient
    }
  end

  def start_link({tenant_id, prospect_id}) do
    GenServer.start_link(__MODULE__, {tenant_id, prospect_id}, name: via(prospect_id))
  end

  defp via(prospect_id), do: {:via, Registry, {Nerve.Workflows.Registry, prospect_id}}

  @impl true
  def init({tenant_id, prospect_id}) do
    tenant = Tenancy.get_tenant!(tenant_id)
    Phoenix.PubSub.subscribe(Nerve.PubSub, Outreach.topic(tenant))
    {:ok, %{tenant: tenant, prospect_id: prospect_id}}
  end

  @impl true
  def handle_info({:draft_resolved, draft}, %{tenant: tenant, prospect_id: pid} = state) do
    Workflows.resume_after_approval(tenant, pid, draft)
    {:noreply, state}
  end

  def handle_info(_msg, state), do: {:noreply, state}
end
