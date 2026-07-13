defmodule NerveWeb.LinkedInAccountsLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.LinkedIn

  setup %{conn: conn} do
    tenant = tenant_fixture()
    user = user_fixture(tenant, %{role: "admin"})
    %{conn: log_in_user(conn, tenant, user), tenant: tenant}
  end

  test "creates a paused account shell from the MVP LinkedIn route", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/linkedin")

    html =
      render_submit(view, "create", %{
        "account" => %{
          "name" => "Founder account",
          "profile_url" => "https://www.linkedin.com/in/founder",
          "timezone" => "Africa/Casablanca"
        }
      })

    assert html =~ "Founder account"
    assert html =~ "Session"
    assert html =~ "Missing"

    [account] = LinkedIn.list_accounts(ctx.tenant)
    assert account.status == "paused"
    assert account.health_status == "unknown"
    assert account.profile_url == "https://www.linkedin.com/in/founder"
  end

  test "rejects operators from sensitive LinkedIn connection controls", ctx do
    operator = user_fixture(ctx.tenant, %{role: "operator"})
    conn = log_in_user(build_conn(), ctx.tenant, operator)

    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/linkedin")
  end

  test "saves connection material without rendering secrets", ctx do
    account = linkedin_account_fixture(ctx.tenant, %{status: "paused", health_status: "unknown"})
    {:ok, view, _html} = live(ctx.conn, ~p"/linkedin-accounts")

    html =
      render_submit(view, "save_connection", %{
        "_id" => account.id,
        "connection" => %{
          "proxy_url" => "http://operator:secret@proxy.example:8000",
          "session_state" => ~s({"cookies":[],"origins":[]}),
          "timezone" => "Africa/Casablanca"
        }
      })

    assert html =~ "Connection material saved"
    assert html =~ "http://***:***@proxy.example:8000"
    refute html =~ "operator:secret"
    refute html =~ ~s({"cookies":[],"origins":[]})

    updated = LinkedIn.get_account!(ctx.tenant, account.id)
    assert updated.proxy_url == "http://operator:secret@proxy.example:8000"
    assert updated.session_state == ~s({"cookies":[],"origins":[]})
    assert updated.status == "paused"
    assert updated.pause_reason == "connection_material_changed"
  end

  test "validates a connected account before automation can activate", ctx do
    account = linkedin_account_fixture(ctx.tenant, %{status: "paused", health_status: "unknown"})

    Req.Test.stub(Nerve.LinkedIn.SessionClient, fn conn ->
      Req.Test.json(conn, %{
        "ok" => true,
        "session_health" => "ok",
        "authenticated_profile_url" => account.profile_url,
        "profile_identifier" => profile_identifier(account.profile_url),
        "egress_ip" => "203.0.113.10",
        "egress_timezone" => account.timezone,
        "egress_country" => "MA",
        "proxy_fingerprint" => String.duplicate("a", 64),
        "connection_version" => account.connection_version,
        "storage_state" => %{"cookies" => [], "origins" => []}
      })
    end)

    {:ok, view, _html} = live(ctx.conn, ~p"/linkedin")

    html = render_click(view, "validate", %{"id" => account.id})

    assert html =~ "Authenticated LinkedIn identity and dedicated proxy egress are verified"
    updated = LinkedIn.get_account!(ctx.tenant, account.id)
    assert updated.status == "active"
    assert updated.health_status == "healthy"
  end

  test "every material connection edit pauses an active account", ctx do
    fields = [
      {"profile_url", "https://www.linkedin.com/in/changed-profile/"},
      {"proxy_url", "http://changed.proxy.invalid:9000"},
      {"session_state", ~s({"cookies":[{"name":"li_at"}],"origins":[]})},
      {"locale", "fr-FR"},
      {"timezone", "Europe/Paris"}
    ]

    Enum.each(fields, fn {field, value} ->
      account = linkedin_account_fixture(ctx.tenant)
      {:ok, view, _html} = live(ctx.conn, ~p"/linkedin")

      render_submit(view, "save_connection", %{
        "_id" => account.id,
        "connection" => %{field => value}
      })

      updated = LinkedIn.get_account!(ctx.tenant, account.id)
      assert updated.status == "paused", "#{field} did not pause the account"
      assert updated.health_status == "unknown"
      assert updated.pause_reason == "connection_material_changed"
    end)
  end

  test "validation fails closed when session or proxy material is missing", ctx do
    {:ok, account} =
      LinkedIn.create_account(ctx.tenant, %{
        name: "Missing material",
        profile_url: "https://www.linkedin.com/in/missing",
        timezone: "Africa/Casablanca"
      })

    {:ok, view, _html} = live(ctx.conn, ~p"/linkedin")

    html = render_click(view, "validate", %{"id" => account.id})

    assert html =~ "Validation failed: Session State Missing."
    updated = LinkedIn.get_account!(ctx.tenant, account.id)
    assert updated.status == "paused"
    assert updated.pause_reason == "session_state_missing"
  end

  test "marks an active account for explicit re-auth", ctx do
    account = linkedin_account_fixture(ctx.tenant)
    {:ok, view, _html} = live(ctx.conn, ~p"/linkedin")

    html = render_click(view, "require_reauth", %{"id" => account.id})

    assert html =~ "Re-auth required. Paste a fresh Playwright storageState below"
    assert html =~ "Require re-auth"

    updated = LinkedIn.get_account!(ctx.tenant, account.id)
    assert updated.status == "paused"
    assert updated.health_status == "unhealthy"
    assert updated.pause_reason == "reauth_required"
  end

  test "pauses an active account immediately", ctx do
    account = linkedin_account_fixture(ctx.tenant)
    {:ok, view, _html} = live(ctx.conn, ~p"/linkedin-accounts")

    html = render_click(view, "pause", %{"id" => account.id})

    assert html =~ "LinkedIn account paused."
    assert html =~ "30"
    assert LinkedIn.get_account!(ctx.tenant, account.id).status == "paused"
  end

  defp profile_identifier(url) do
    url |> URI.parse() |> Map.fetch!(:path) |> String.split("/", trim: true) |> List.last()
  end
end
