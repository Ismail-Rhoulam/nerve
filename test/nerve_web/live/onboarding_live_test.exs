defmodule NerveWeb.OnboardingLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.{Prospects, Targeting}

  setup %{conn: conn} do
    tenant = tenant_fixture(%{name: "Acme Onboarding"})
    user = user_fixture(tenant, %{role: "operator"})

    %{
      conn: log_in_user(conn, tenant, user),
      tenant: tenant
    }
  end

  test "operator saves an ICP and sees readiness plus sourcing plan", %{
    conn: conn,
    tenant: tenant
  } do
    {:ok, view, html} = live(conn, ~p"/onboarding")

    assert html =~ "Define your ICP"
    assert html =~ "No active ICP yet"

    render_submit(view, "save", %{
      "icp" => %{
        "name" => "Enterprise PLG",
        "titles" => "Head of Growth, VP Marketing",
        "seniority" => "director",
        "industries" => "SaaS",
        "geos" => "Spain",
        "company_size_bands" => "51-200",
        "post_urls" => "https://www.linkedin.com/posts/abc",
        "account_urls" => "https://www.linkedin.com/company/acme",
        "topics" => "product-led growth",
        "intent_triggers" => "hiring sales",
        "daily_source_cap" => "12"
      }
    })

    html = render(view)
    assert html =~ "ICP saved"
    assert html =~ "Enterprise PLG"
    assert html =~ "100% strong"
    assert html =~ "Post engagers"
    assert html =~ "Account activity"
    assert html =~ "Topic search"
    assert html =~ "Run discovery now"

    [icp] = Targeting.list_active(tenant)
    assert icp.daily_source_cap == 12
    assert icp.signals["intent_triggers"] == ["hiring sales"]
  end

  test "operator can run discovery immediately from an active ICP", %{conn: conn, tenant: tenant} do
    stub_scoring_fit(82, "priority")
    stub_discover([candidate("warm-growth")])

    {:ok, icp} =
      Targeting.create_icp(tenant, %{
        name: "Signal-led growth",
        targeting: %{
          "titles" => ["Head of Growth"],
          "seniority" => "director",
          "industries" => ["SaaS"],
          "geos" => ["Spain"],
          "company_size_bands" => ["51-200"]
        },
        signals: %{"post_urls" => ["https://www.linkedin.com/posts/abc"]},
        daily_source_cap: 5
      })

    {:ok, view, _html} = live(conn, ~p"/onboarding")

    render_click(view, "run_discovery", %{"id" => icp.id})

    html = render(view)
    assert html =~ "Discovery finished - imported 1, skipped 0."
    assert html =~ "Imported 1, skipped 0"

    [prospect] = Prospects.list(tenant)
    assert prospect.full_name == "Cand warm-growth"
    assert prospect.fit_score == 82
    assert prospect.fit_features["discovery_reason"] == "commented_on_seed_post"
  end

  defp stub_scoring_fit(score, band) do
    Req.Test.stub(Nerve.Scoring.Client, fn conn ->
      Req.Test.json(conn, %{"fit_score" => score, "band" => band, "contributions" => %{}})
    end)
  end

  defp stub_discover(candidates) do
    Req.Test.stub(Nerve.Discovery.Client, fn conn ->
      Req.Test.json(conn, %{"ok" => true, "candidates" => candidates, "next_cursor" => nil})
    end)
  end

  defp candidate(slug) do
    %{
      "linkedin_url" => "https://www.linkedin.com/in/#{slug}",
      "full_name" => "Cand #{slug}",
      "headline" => "Head of Growth at Acme",
      "title" => "Head of Growth",
      "company" => "Acme",
      "location" => "Madrid, Spain",
      "signal" => %{
        "type" => "commented",
        "source_url" => "https://www.linkedin.com/posts/abc",
        "detail" => nil
      }
    }
  end
end
