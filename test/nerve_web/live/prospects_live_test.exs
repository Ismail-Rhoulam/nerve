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
    assert html =~ "Draft outreach message"
    assert html =~ "Fit 82 and Warmth 55 crossed"
    assert html =~ "Nora Connect"
    assert html =~ "Start engagement sequence"
    assert html =~ "Will Warm"
    assert html =~ "Keep warming and log inbound signals"
    assert html =~ "Liam Low"
    assert html =~ "Do not spend LinkedIn actions"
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
