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
    assert hd(entries).decision.action_level == :act_now
    assert hd(entries).decision.summary =~ "Ready"
    assert "Priority ICP fit" in hd(entries).decision.fit_reasons
    assert "Connection live" in hd(entries).decision.warmth_reasons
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

  test "priority_queue supports operator search filters and alternate sorting", %{tenant: tenant} do
    maya =
      prospect(
        tenant,
        "Maya Revenue",
        92,
        65,
        %{connected: true, status: "warm"},
        %{
          company_name: "Pipeline Labs",
          title: "Revenue Operations Director",
          fit_features: %{"source_band" => "linkedin_post", "signal_type" => "budget_comment"}
        }
      )

    omar =
      prospect(
        tenant,
        "Omar Finance",
        68,
        82,
        %{connected: true, status: "qualified"},
        %{
          company_name: "Ledgerly",
          fit_features: %{"source_band" => "competitor_comment"}
        }
      )

    prospect(
      tenant,
      "Iris Low",
      38,
      45,
      %{connected: true, status: "warm"},
      %{
        company_name: "Pipeline Labs",
        fit_features: %{"source_band" => "linkedin_post"}
      }
    )

    assert [entry] =
             Prospects.priority_queue(tenant,
               query: "pipeline",
               status: "warm",
               fit_band: "priority",
               source_band: "linkedin_post"
             )

    assert entry.prospect.id == maya.id

    entries = Prospects.priority_queue(tenant, sort: "warmth")
    assert hd(entries).prospect.id == omar.id
  end

  defp prospect(tenant, name, fit, warmth, lifecycle_attrs \\ %{}, import_attrs \\ %{}) do
    default_features = %{
      "seniority" => "director",
      "signal_type" => "pricing_post_engagement",
      "source_band" => "topic_thread",
      "discovery_reason" => "growth_stack_research"
    }

    fit_features = Map.merge(default_features, Map.get(import_attrs, :fit_features, %{}))

    {:ok, prospect} =
      Prospects.import_suspect(
        tenant,
        %{
          full_name: name,
          linkedin_url: "https://www.linkedin.com/in/#{System.unique_integer([:positive])}",
          title: Map.get(import_attrs, :title, "Growth Lead"),
          company_name: Map.get(import_attrs, :company_name, "Acme"),
          fit_features: fit_features
        }
        |> Map.merge(Map.drop(import_attrs, [:fit_features]))
      )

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
