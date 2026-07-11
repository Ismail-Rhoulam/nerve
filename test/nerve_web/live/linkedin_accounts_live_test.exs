defmodule NerveWeb.LinkedInAccountsLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.LinkedIn

  setup %{conn: conn} do
    tenant = tenant_fixture()
    user = user_fixture(tenant, %{role: "admin"})
    %{conn: log_in_user(conn, tenant, user), tenant: tenant}
  end

  test "creates a paused account and never exposes its connection material", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/linkedin-accounts")

    html =
      render_submit(view, "save", %{
        "account" => %{
          "name" => "Founder account",
          "profile_url" => "https://www.linkedin.com/in/founder",
          "timezone" => "Africa/Casablanca",
          "proxy_url" => "http://operator:secret@proxy.example:8000",
          "session_state" => ~s({"cookies":[]})
        }
      })

    assert html =~ "Account saved. Validate it before automation."
    assert html =~ "Founder account"
    refute html =~ "operator:secret"
    refute html =~ ~s({"cookies":[]})

    [account] = LinkedIn.list_accounts(ctx.tenant)
    assert account.status == "paused"
    assert account.health_status == "unknown"
  end

  test "pauses an active account immediately", ctx do
    account = linkedin_account_fixture(ctx.tenant)
    {:ok, view, _html} = live(ctx.conn, ~p"/linkedin-accounts")

    html = render_click(view, "pause", %{"id" => account.id})

    assert html =~ "Account paused."
    assert html =~ "30 actions remaining today"
    assert LinkedIn.get_account!(ctx.tenant, account.id).status == "paused"
  end
end
