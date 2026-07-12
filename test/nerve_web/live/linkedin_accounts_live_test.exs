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

  test "saves connection material without rendering secrets", ctx do
    account = linkedin_account_fixture(ctx.tenant, %{status: "paused", health_status: "unknown"})
    {:ok, view, _html} = live(ctx.conn, ~p"/linkedin-accounts")

    html =
      render_submit(view, "save_connection", %{
        "_id" => account.id,
        "connection" => %{
          "proxy_url" => "http://operator:secret@proxy.example:8000",
          "session_state" => ~s({"cookies":[]}),
          "timezone" => "Africa/Casablanca"
        }
      })

    assert html =~ "Connection material saved"
    assert html =~ "http://***:***@proxy.example:8000"
    refute html =~ "operator:secret"
    refute html =~ ~s({"cookies":[]})

    updated = LinkedIn.get_account!(ctx.tenant, account.id)
    assert updated.proxy_url == "http://operator:secret@proxy.example:8000"
    assert updated.session_state == ~s({"cookies":[]})
    assert updated.status == "paused"
    assert updated.pause_reason == "connection_material_changed"
  end

  test "validates a connected account before automation can activate", ctx do
    Req.Test.stub(Nerve.LinkedIn.SessionClient, fn conn ->
      Req.Test.json(conn, %{"outcome" => "succeeded"})
    end)

    account = linkedin_account_fixture(ctx.tenant, %{status: "paused", health_status: "unknown"})
    {:ok, view, _html} = live(ctx.conn, ~p"/linkedin")

    html = render_click(view, "validate", %{"id" => account.id})

    assert html =~ "dry-run health check are valid"
    updated = LinkedIn.get_account!(ctx.tenant, account.id)
    assert updated.status == "active"
    assert updated.health_status == "healthy"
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

    assert html =~ "LinkedIn account marked for re-auth."
    assert html =~ "Re-auth"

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
end
