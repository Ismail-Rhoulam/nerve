defmodule Nerve.BrowserOpsTest do
  use Nerve.DataCase, async: false

  alias Nerve.{BrowserOps, Inbox, LinkedIn, Repo, Tenancy}
  alias Nerve.LinkedIn.ProxyAssignment

  setup do
    tenant = tenant_fixture()
    account = linkedin_account_fixture(tenant, %{locale: "fr-FR", timezone: "Africa/Casablanca"})
    campaign = active_campaign_fixture(tenant, %{linkedin_account: account})
    prospect = prospect_fixture(tenant)

    %{tenant: tenant, account: account, campaign: campaign, prospect: prospect}
  end

  test "dispatch sends validated geo, version, and egress evidence to the worker", ctx do
    assignment = LinkedIn.proxy_assignment(ctx.tenant, ctx.account)

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)

      assert request["locale"] == ctx.account.locale
      assert request["timezone_id"] == ctx.account.timezone
      assert request["connection_version"] == ctx.account.connection_version
      assert request["expected_egress_ip"] == assignment.verified_egress_ip
      assert request["expected_proxy_fingerprint"] == assignment.verified_fingerprint

      Req.Test.json(conn, success_response("worker-refreshed"))
    end)

    assert {:ok, :done} = dispatch(ctx, ctx.account, "geo-contract-valid")
  end

  test "a connection edit between account load and dispatch fences the stale snapshot", ctx do
    stale = LinkedIn.get_account!(ctx.tenant, ctx.account.id)

    assert {:ok, edited} =
             LinkedIn.update_connection(ctx.tenant, stale, %{
               proxy_url: "http://edited:secret@proxy.example:9000"
             })

    assert edited.connection_version == stale.connection_version + 1

    assert {:error, {:connection_not_verified, :connection_version_changed}} =
             dispatch(ctx, stale, "stale-snapshot")

    assert LinkedIn.get_account!(ctx.tenant, stale.id).status == "paused"
  end

  test "missing and stale verification block dispatch before the worker", ctx do
    for {field, value, expected} <- [
          {:verified_at, nil, :proxy_verification_missing},
          {:verified_at, DateTime.add(DateTime.utc_now(), -3_600, :second),
           :proxy_verification_stale}
        ] do
      account = linkedin_account_fixture(ctx.tenant)
      campaign = active_campaign_fixture(ctx.tenant, %{linkedin_account: account})
      set_assignment(ctx.tenant, account, %{field => value})

      assert {:error, {:connection_not_verified, ^expected}} =
               BrowserOps.dispatch(
                 ctx.tenant,
                 account,
                 campaign,
                 ctx.prospect,
                 :like,
                 %{post_url: "https://www.linkedin.com/feed/update/urn:li:activity:1/"},
                 idempotency_key: "verification-#{field}-#{account.id}"
               )

      assert LinkedIn.get_account!(ctx.tenant, account.id).status == "paused"
    end
  end

  test "a live egress mismatch pauses the account before mutation", ctx do
    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      conn
      |> Plug.Conn.put_status(502)
      |> Req.Test.json(%{
        "outcome" => "failed_safe",
        "session_health" => "ok",
        "error" => "proxy_egress_mismatch",
        "external_evidence" => %{"mutation_attempted" => false}
      })
    end)

    assert {:error, {:proxy_verification_failed, "proxy_egress_mismatch"}} =
             dispatch(ctx, ctx.account, "rotated-egress-valid")

    updated = LinkedIn.get_account!(ctx.tenant, ctx.account.id)
    assert updated.status == "paused"
    assert updated.pause_reason == "proxy_egress_mismatch"
  end

  test "action and inbox sync serialize and the inbox receives the refreshed action state", ctx do
    test_pid = self()

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)

      case conn.request_path do
        "/execute" ->
          send(test_pid, {:action_request, self()})
          receive do: (:release_action -> :ok)
          Req.Test.json(conn, success_response("from-action"))

        "/inbox/sync" ->
          send(test_pid, {:inbox_request, request["storage_state"]})

          Req.Test.json(conn, %{
            "ok" => true,
            "session_health" => "ok",
            "messages" => [],
            "storage_state" => storage_state("from-inbox")
          })
      end
    end)

    action = Task.async(fn -> dispatch(ctx, ctx.account, "serialized-action") end)
    assert_receive {:action_request, action_request_pid}

    inbox = Task.async(fn -> Inbox.sync_account(ctx.tenant, ctx.account) end)
    refute_receive {:inbox_request, _state}, 100
    send(action_request_pid, :release_action)

    assert {:ok, :done} = Task.await(action, 5_000)
    assert_receive {:inbox_request, inbox_state}
    assert get_in(inbox_state, ["cookies", Access.at(0), "value"]) == "from-action"
    assert {:ok, []} = Task.await(inbox, 5_000)

    final = LinkedIn.get_account!(ctx.tenant, ctx.account.id)

    assert get_in(Jason.decode!(final.session_state), ["cookies", Access.at(0), "value"]) ==
             "from-inbox"
  end

  defp dispatch(ctx, account, key) do
    BrowserOps.dispatch(
      ctx.tenant,
      account,
      ctx.campaign,
      ctx.prospect,
      :like,
      %{post_url: "https://www.linkedin.com/feed/update/urn:li:activity:1/"},
      idempotency_key: key
    )
  end

  defp set_assignment(tenant, account, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      account.id
      |> then(&Repo.get!(ProxyAssignment, &1))
      |> ProxyAssignment.changeset(attrs)
      |> Repo.update!()
    end)
  end

  defp success_response(value) do
    %{
      "outcome" => "succeeded",
      "external_evidence" => %{"mutation_attempted" => true},
      "storage_state" => storage_state(value)
    }
  end

  defp storage_state(value) do
    %{
      "cookies" => [%{"name" => "li_at", "value" => value, "domain" => ".linkedin.com"}],
      "origins" => []
    }
  end
end
