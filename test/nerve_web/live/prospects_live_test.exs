defmodule NerveWeb.ProspectsLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.Prospects

  setup %{conn: conn} do
    tenant = tenant_fixture()
    user = user_fixture(tenant)

    %{
      conn: log_in_user(conn, tenant, user),
      tenant: tenant
    }
  end

  test "shows scoring priority, next action, and reason for each prospect", %{
    conn: conn,
    tenant: tenant
  } do
    prospect(tenant, "Jane Ready", 82, 55, %{connected: true, status: "warm"})
    prospect(tenant, "Nora Connect", 90, 25)
    prospect(tenant, "Will Warm", 78, 20, %{connected: true, status: "warm"})
    prospect(tenant, "Liam Low", 30, 80, %{connected: true})

    {:ok, _view, html} = live(conn, ~p"/prospects")

    assert html =~ "Ready outreach"
    assert html =~ "Needs connection"
    assert html =~ "Jane Ready"
    assert html =~ "Ready for outreach"
    assert html =~ "Act now"
    assert html =~ "Connection live"
    assert html =~ "Draft outreach message"
    assert html =~ "Fit 82 and Warmth 55 crossed"
    assert html =~ "Nora Connect"
    assert html =~ "Prepare"
    assert html =~ "Start engagement sequence"
    assert html =~ "Connection not accepted"
    assert html =~ "Will Warm"
    assert html =~ "Wait"
    assert html =~ "Keep warming and log inbound signals"
    assert html =~ "Liam Low"
    assert html =~ "Hold"
    assert html =~ "Do not spend LinkedIn actions"
  end

  test "filters and sorts the prospect command center", %{conn: conn, tenant: tenant} do
    prospect(
      tenant,
      "Maya Revenue",
      92,
      65,
      %{connected: true, status: "warm"},
      %{
        company_name: "Pipeline Labs",
        title: "Revenue Operations Director",
        fit_features: %{
          "source_band" => "linkedin_post",
          "signal_type" => "budget_comment"
        }
      }
    )

    prospect(
      tenant,
      "Omar Finance",
      68,
      82,
      %{connected: true, status: "qualified"},
      %{
        company_name: "Ledgerly",
        title: "Finance Lead",
        fit_features: %{
          "source_band" => "competitor_comment",
          "signal_type" => "vendor_switch"
        }
      }
    )

    prospect(
      tenant,
      "Iris Low",
      38,
      90,
      %{connected: true, status: "warm"},
      %{
        company_name: "Pipeline Labs",
        title: "Community Manager",
        fit_features: %{"source_band" => "linkedin_post"}
      }
    )

    {:ok, view, html} = live(conn, ~p"/prospects")

    assert html =~ "3 shown"
    assert html =~ "Maya Revenue"
    assert html =~ "Omar Finance"
    assert html =~ "Iris Low"

    html =
      render_change(view, "filter", %{
        "filters" => %{
          "q" => "pipeline",
          "status" => "warm",
          "fit_band" => "priority",
          "source_band" => "linkedin_post",
          "sort" => "fit"
        }
      })

    assert html =~ "1 shown"
    assert html =~ "Maya Revenue"
    refute html =~ "Omar Finance"
    refute html =~ "Iris Low"

    html =
      render_change(view, "filter", %{
        "filters" => %{
          "q" => "",
          "status" => "",
          "fit_band" => "",
          "source_band" => "",
          "sort" => "warmth"
        }
      })

    assert html =~ "3 shown"
    assert html =~ "Highest Warmth"
    assert html =~ "Omar Finance"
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
