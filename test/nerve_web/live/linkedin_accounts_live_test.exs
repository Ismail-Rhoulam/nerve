defmodule NerveWeb.LinkedInAccountsLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.{BrowserOps, LinkedInAccounts, Scheduler}

  setup %{conn: conn} do
    tenant = tenant_fixture(%{name: "LinkedIn Ops"})
    user = user_fixture(tenant, %{role: "admin"})

    %{
      conn: log_in_user(conn, tenant, user),
      tenant: tenant
    }
  end

  test "shows account safety state, proxy assignment, and account-scoped quota", %{
    conn: conn,
    tenant: tenant
  } do
    account = LinkedInAccounts.default!(tenant)
    assert :ok = Scheduler.reserve_for_account(tenant, account, :follow)

    {:ok, _view, html} = live(conn, ~p"/linkedin")

    assert html =~ "LinkedIn accounts"
    assert html =~ "Default LinkedIn account"
    assert html =~ "Default"
    assert html =~ "Active"
    assert html =~ "#{account.id}.json"
    assert html =~ "29/30"
    assert html =~ "http://proxy-#{String.slice(account.id, 0, 8)}.example.test:8000"
  end

  test "admin can create an account and assign its dedicated proxy", %{
    conn: conn,
    tenant: tenant
  } do
    {:ok, view, _html} = live(conn, ~p"/linkedin")

    html =
      render_submit(view, "create_account", %{
        "account" => %{
          "label" => "AE Morocco",
          "session_key" => "ae-morocco",
          "timezone" => "Africa/Casablanca"
        }
      })

    assert html =~ "LinkedIn account AE Morocco created."
    assert html =~ "AE Morocco"

    account =
      tenant
      |> LinkedInAccounts.list()
      |> Enum.find(&(&1.session_key == "ae-morocco"))

    assert account

    html =
      render_submit(view, "save_proxy", %{
        "_id" => account.id,
        "proxy" => %{
          "proxy_url" => "http://user:secret@ma-proxy.example.test:8000",
          "provider_ref" => "ma-zone"
        }
      })

    assert html =~ "Proxy saved for AE Morocco."
    assert html =~ "http://***:***@ma-proxy.example.test:8000"

    proxy = BrowserOps.proxy_assignment_for(tenant, account)
    assert proxy.status == "active"
    assert proxy.proxy_url == "http://user:secret@ma-proxy.example.test:8000"
    assert proxy.provider_ref == "ma-zone"
  end

  test "admin can mark an account for re-auth and reactivate it after proxy is present", %{
    conn: conn,
    tenant: tenant
  } do
    account = LinkedInAccounts.default!(tenant)

    {:ok, view, _html} = live(conn, ~p"/linkedin")

    html = render_click(view, "require_reauth", %{"id" => account.id})
    assert html =~ "LinkedIn account marked for re-auth."
    assert html =~ "Reauth Required"

    html = render_click(view, "reactivate_account", %{"id" => account.id})
    assert html =~ "LinkedIn account activated."
    assert html =~ "Active"

    assert LinkedInAccounts.get!(tenant, account.id).status == "active"
  end

  test "viewer cannot manage LinkedIn accounts", %{tenant: tenant} do
    viewer = user_fixture(tenant, %{role: "viewer"})
    conn = log_in_user(build_conn(), tenant, viewer)

    {:ok, view, _html} = live(conn, ~p"/linkedin")

    html =
      render_submit(view, "create_account", %{
        "account" => %{
          "label" => "Blocked account",
          "session_key" => "blocked-account",
          "timezone" => "Africa/Casablanca"
        }
      })

    assert html =~ "You do not have permission to manage LinkedIn accounts."
    refute Enum.any?(LinkedInAccounts.list(tenant), &(&1.session_key == "blocked-account"))
  end
end
