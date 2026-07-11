defmodule Nerve.LinkedInAccountsTest do
  use Nerve.DataCase, async: false

  alias Nerve.{BrowserOps, LinkedInAccounts, Tenancy}
  alias Nerve.BrowserOps.{ActionAttempt, Assignment}

  setup do
    parent = self()

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(parent, {:browser_execute, Jason.decode!(body)})

      Req.Test.json(conn, %{
        "ok" => true,
        "session_health" => "ok",
        "result" => %{},
        "events" => []
      })
    end)

    tenant = tenant_fixture()
    prospect = prospect_fixture(tenant)

    %{tenant: tenant, prospect: prospect}
  end

  test "browser dispatch is scoped to the selected LinkedIn account session and proxy", %{
    tenant: tenant,
    prospect: prospect
  } do
    default_account = LinkedInAccounts.default!(tenant)

    {:ok, second_account} =
      LinkedInAccounts.create_account(tenant, %{
        label: "AE Morocco",
        session_key: "ae-morocco",
        timezone: "Africa/Casablanca"
      })

    {:ok, _} =
      BrowserOps.provision_account_proxy(
        tenant,
        default_account,
        "http://default-proxy.example.test:8000",
        "default"
      )

    {:ok, _} =
      BrowserOps.provision_account_proxy(
        tenant,
        second_account,
        "http://second-proxy.example.test:8000",
        "second"
      )

    assert {:ok, :done} =
             BrowserOps.dispatch(
               tenant,
               prospect,
               :follow,
               %{profile_url: prospect.linkedin_url},
               linkedin_account: default_account
             )

    assert_receive {:browser_execute,
                    %{
                      "user_id" => default_account_id,
                      "proxy_url" => "http://default-proxy.example.test:8000"
                    }}

    assert default_account_id == default_account.id

    assert {:ok, :done} =
             BrowserOps.dispatch(
               tenant,
               prospect,
               :follow,
               %{profile_url: prospect.linkedin_url},
               linkedin_account: second_account
             )

    assert_receive {:browser_execute,
                    %{
                      "user_id" => second_account_id,
                      "proxy_url" => "http://second-proxy.example.test:8000"
                    }}

    assert second_account_id == second_account.id

    {attempts, default_assignment, second_assignment} =
      Tenancy.with_tenant(tenant, fn ->
        attempts =
          Repo.all(
            from a in ActionAttempt,
              where: a.prospect_id == ^prospect.id,
              order_by: [asc: a.inserted_at]
          )

        {
          attempts,
          Repo.get!(Assignment, default_account.id),
          Repo.get!(Assignment, second_account.id)
        }
      end)

    assert Enum.map(attempts, & &1.linkedin_account_id) == [
             default_account.id,
             second_account.id
           ]

    assert default_assignment.request_count == 1
    assert second_assignment.request_count == 1
  end

  test "browser dispatch fails closed and pauses the selected account when proxy is missing", %{
    tenant: tenant,
    prospect: prospect
  } do
    {:ok, account} =
      LinkedInAccounts.create_account(tenant, %{
        label: "No proxy yet",
        session_key: "no-proxy-yet"
      })

    assert {:error, {:account_paused, :proxy_not_configured}} =
             BrowserOps.dispatch(
               tenant,
               prospect,
               :follow,
               %{profile_url: prospect.linkedin_url},
               linkedin_account: account
             )

    refute_receive {:browser_execute, _}

    paused = LinkedInAccounts.get!(tenant, account.id)
    assert paused.status == "paused"
    assert paused.pause_reason == "proxy_not_configured"
  end
end
