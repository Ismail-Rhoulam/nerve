defmodule Nerve.ProspectsPriorityTest do
  use Nerve.DataCase, async: false

  alias Nerve.Prospects

  setup do
    %{tenant: tenant_fixture()}
  end

  test "priority_queue classifies prospects and orders the next best actions", %{tenant: tenant} do
    ready = prospect(tenant, "Jane Ready", 82, 55, %{connected: true, status: "warm"})
    needs_connection = prospect(tenant, "Nora Connect", 90, 25)
    warming = prospect(tenant, "Will Warm", 78, 20, %{connected: true, status: "warm"})
    low_fit = prospect(tenant, "Liam Low", 30, 80, %{connected: true})
    terminal = prospect(tenant, "Sasha SQL", 95, 80, %{connected: true, status: "sql"})

    entries = Prospects.priority_queue(tenant)

    assert Enum.map(entries, & &1.prospect.id) == [
             ready.id,
             needs_connection.id,
             warming.id,
             low_fit.id,
             terminal.id
           ]

    assert Enum.map(entries, & &1.category) == [
             :ready_for_outreach,
             :needs_connection,
             :warming_up,
             :low_fit,
             :paused_or_done
           ]

    assert hd(entries).next_action == "Draft outreach message"
    assert hd(entries).reason =~ "Fit 82 and Warmth 55 crossed"
  end

  test "priority_queue can hide low-Fit and terminal prospects for the action surface", %{
    tenant: tenant
  } do
    ready = prospect(tenant, "Jane Ready", 82, 55, %{connected: true, status: "warm"})
    prospect(tenant, "Liam Low", 30, 80, %{connected: true})
    prospect(tenant, "Sasha SQL", 95, 80, %{connected: true, status: "sql"})

    entries = Prospects.priority_queue(tenant, include_low_fit: false, include_terminal: false)

    assert Enum.map(entries, & &1.prospect.id) == [ready.id]
    assert Enum.map(entries, & &1.category) == [:ready_for_outreach]
  end

  defp prospect(tenant, name, fit, warmth, lifecycle_attrs \\ %{}) do
    {:ok, prospect} =
      Prospects.import_suspect(tenant, %{
        full_name: name,
        linkedin_url: "https://www.linkedin.com/in/#{System.unique_integer([:positive])}",
        title: "Growth Lead",
        company_name: "Acme"
      })

    {:ok, prospect} =
      Prospects.apply_scores(tenant, prospect, %{
        fit_score: fit,
        fit_band: fit_band(fit),
        warmth_score: warmth
      })

    {:ok, prospect} = Prospects.update_lifecycle(tenant, prospect, lifecycle_attrs)
    prospect
  end

  defp fit_band(fit) when fit >= 70, do: "priority"
  defp fit_band(fit) when fit >= 50, do: "standard"
  defp fit_band(_fit), do: "discard"
end
