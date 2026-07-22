defmodule Nerve.BrowserOpsTest do
  use Nerve.DataCase, async: false

  alias Nerve.{ActionAttempts, BrowserOps, Inbox, LinkedIn, Prospects, Repo, Tenancy, Workflows}
  alias Nerve.LinkedIn.ProxyAssignment

  setup do
    tenant = tenant_fixture()
    account = linkedin_account_fixture(tenant, %{locale: "fr-FR", timezone: open_timezone()})
    campaign = active_campaign_fixture(tenant, %{linkedin_account: account})
    prospect = prospect_fixture(tenant)
    {:ok, prospect} = Prospects.apply_scores(tenant, prospect, %{fit_score: 80})
    {:ok, state} = Workflows.start_campaign_prospect(tenant, campaign, prospect)

    %{tenant: tenant, account: account, campaign: campaign, prospect: prospect, state: state}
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

      Req.Test.json(conn, success_response(ctx, "worker-refreshed"))
    end)

    assert {:ok, :done} = dispatch(ctx, ctx.account, "geo-contract-valid")
  end

  test "a connection edit between account load and dispatch fences the stale snapshot", ctx do
    stale = LinkedIn.get_account!(ctx.tenant, ctx.account.id)

    assert {:ok, edited} =
             LinkedIn.update_connection(ctx.tenant, stale, %{
               session_state: ~s({"cookies":[{"name":"li_at","value":"edited"}],"origins":[]})
             })

    assert edited.connection_version == stale.connection_version + 1

    assert {:error, :authorization_snapshot_changed} =
             dispatch(ctx, stale, "stale-snapshot")

    assert LinkedIn.get_account!(ctx.tenant, stale.id).status == "paused"
  end

  test "missing verification blocks dispatch before the worker", ctx do
    set_assignment(ctx.tenant, ctx.account, %{verified_at: nil})

    assert {:error, :proxy_verification_missing} =
             dispatch(ctx, ctx.account, "verification-missing")
  end

  test "old verification is refreshed by the worker's live pre-dispatch evidence", ctx do
    old = DateTime.add(DateTime.utc_now(), -3_600, :second)
    set_assignment(ctx.tenant, ctx.account, %{verified_at: old})

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      Req.Test.json(conn, success_response(ctx, "fresh-after-live-check"))
    end)

    assert {:ok, :done} = dispatch(ctx, ctx.account, "verification-refresh")
    refreshed = LinkedIn.proxy_assignment(ctx.tenant, ctx.account)
    assert DateTime.compare(refreshed.verified_at, old) == :gt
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

  test "action and inbox HTTP calls do not hold database locks across the network", ctx do
    test_pid = self()

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)

      case conn.request_path do
        "/execute" ->
          send(test_pid, {:action_request, self()})
          receive do: (:release_action -> :ok)
          Req.Test.json(conn, success_response(ctx, "from-action"))

        "/inbox/sync" ->
          send(test_pid, {:inbox_request, request["storage_state"]})

          Req.Test.json(conn, %{
            "ok" => true,
            "session_health" => "ok",
            "messages" => [],
            "storage_state" => storage_state("from-inbox"),
            "egress_ip" => LinkedIn.proxy_assignment(ctx.tenant, ctx.account).verified_egress_ip,
            "egress_timezone" => ctx.account.timezone,
            "proxy_fingerprint" =>
              LinkedIn.proxy_assignment(ctx.tenant, ctx.account).verified_fingerprint,
            "connection_version" => ctx.account.connection_version
          })
      end
    end)

    action = Task.async(fn -> dispatch(ctx, ctx.account, "serialized-action") end)
    assert_receive {:action_request, action_request_pid}, 2_000

    inbox = Task.async(fn -> Inbox.sync_account(ctx.tenant, ctx.account) end)
    assert_receive {:inbox_request, _state}
    send(action_request_pid, :release_action)

    assert {:ok, :done} = Task.await(action, 5_000)
    assert {:ok, []} = Task.await(inbox, 5_000)
  end

  test "a crash after worker mutation leaves a durable dispatched attempt and retry does not call worker",
       ctx do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      Agent.update(calls, &(&1 + 1))
      Req.Test.json(conn, success_response(ctx, "mutated-before-crash"))
    end)

    assert_raise RuntimeError, "crash after worker response", fn ->
      BrowserOps.dispatch(
        ctx.tenant,
        ctx.account,
        ctx.campaign,
        ctx.prospect,
        :follow,
        %{profile_url: ctx.prospect.linkedin_url},
        dispatch_opts(ctx, "crash-boundary-attempt",
          after_worker: fn _result -> raise "crash after worker response" end
        )
      )
    end

    assert {:ok, attempt} =
             ActionAttempts.fetch_by_key(ctx.tenant, ctx.account.id, "crash-boundary-attempt")

    assert attempt.outcome == "dispatched"
    attempt_id = attempt.id

    assert {:error, {:reconciliation_required, ^attempt_id}} =
             dispatch(ctx, ctx.account, "crash-boundary-attempt")

    assert Agent.get(calls, & &1) == 1
  end

  test "a stale queued action after campaign pause creates no attempt and makes no worker call",
       ctx do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      Agent.update(calls, &(&1 + 1))
      Req.Test.json(conn, success_response(ctx, "must-not-run"))
    end)

    assert {:ok, _paused} =
             Nerve.Campaigns.update_campaign(ctx.tenant, ctx.campaign, %{status: "paused"})

    assert {:error, :campaign_not_active} = dispatch(ctx, ctx.account, "paused-campaign")
    assert :error = ActionAttempts.fetch_by_key(ctx.tenant, ctx.account.id, "paused-campaign")
    assert Agent.get(calls, & &1) == 0
  end

  test "an unconnected qualified prospect creates no message attempt, reservation, token, or worker call",
       ctx do
    {:ok, prospect} =
      Prospects.apply_scores(ctx.tenant, ctx.prospect, %{fit_score: 90, warmth_score: 90})

    {:ok, calls} = Agent.start_link(fn -> 0 end)

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      Agent.update(calls, &(&1 + 1))
      Req.Test.json(conn, success_response(ctx, "must-not-message"))
    end)

    key = "unconnected-message-attempt"

    assert {:error, :prospect_not_eligible} =
             BrowserOps.dispatch(
               ctx.tenant,
               ctx.account,
               ctx.campaign,
               prospect,
               :message,
               %{profile_url: prospect.linkedin_url, message_body: "Approved body"},
               dispatch_opts(%{ctx | prospect: prospect}, key)
             )

    assert :error = ActionAttempts.fetch_by_key(ctx.tenant, ctx.account.id, key)
    assert Agent.get(calls, & &1) == 0

    reservation_count =
      Tenancy.with_tenant(ctx.tenant, fn ->
        Repo.aggregate(Nerve.Scheduler.Reservation, :count)
      end)

    assert reservation_count == 0
  end

  test "final mutation authorization is one-time and bound to the durable attempt", ctx do
    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)

      assert :ok =
               BrowserOps.authorize_token(
                 request["authorization_token"],
                 request["action_attempt_id"]
               )

      assert {:error, :mutation_authorization_already_consumed} =
               BrowserOps.authorize_token(
                 request["authorization_token"],
                 request["action_attempt_id"]
               )

      Req.Test.json(conn, success_response(ctx, "one-time-authorization"))
    end)

    assert {:ok, :done} = dispatch(ctx, ctx.account, "one-time-authorization")

    assert {:ok, attempt} =
             ActionAttempts.fetch_by_key(ctx.tenant, ctx.account.id, "one-time-authorization")

    assert attempt.authorized_at
    assert attempt.outcome == "succeeded"
  end

  test "campaign pause wins a deterministic race before the final browser mutation", ctx do
    test_pid = self()

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)
      send(test_pid, {:worker_waiting_for_authorization, self(), request})
      receive do: (:authorization_denied -> :ok)

      conn
      |> Plug.Conn.put_status(502)
      |> Req.Test.json(%{
        "outcome" => "failed_safe",
        "session_health" => "ok",
        "error" => "mutation_authorization_denied:409",
        "external_evidence" => %{"mutation_attempted" => false}
      })
    end)

    task = Task.async(fn -> dispatch(ctx, ctx.account, "pause-race-attempt") end)

    assert_receive {:worker_waiting_for_authorization, worker_pid, request}, 2_000

    assert {:ok, _paused} =
             Nerve.Campaigns.update_campaign(ctx.tenant, ctx.campaign, %{status: "paused"})

    assert {:error, :campaign_not_active} =
             BrowserOps.authorize_token(
               request["authorization_token"],
               request["action_attempt_id"]
             )

    send(worker_pid, :authorization_denied)
    assert {:error, {:failed_safe, "mutation_authorization_denied:409"}} = Task.await(task)

    assert {:ok, attempt} =
             ActionAttempts.fetch_by_key(ctx.tenant, ctx.account.id, "pause-race-attempt")

    refute attempt.authorized_at
    assert attempt.outcome == "failed_safe"
  end

  test "human handoff wins a deterministic race and prevents every post-handoff mutation", ctx do
    test_pid = self()

    Req.Test.stub(Nerve.BrowserOps, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)
      send(test_pid, {:handoff_worker_waiting, self(), request})
      receive do: (:authorization_denied -> :ok)

      conn
      |> Plug.Conn.put_status(502)
      |> Req.Test.json(%{
        "outcome" => "failed_safe",
        "session_health" => "ok",
        "error" => "mutation_authorization_denied:409",
        "external_evidence" => %{"mutation_attempted" => false}
      })
    end)

    task = Task.async(fn -> dispatch(ctx, ctx.account, "handoff-race-attempt") end)
    assert_receive {:handoff_worker_waiting, worker_pid, request}, 2_000

    Tenancy.with_tenant(ctx.tenant, fn ->
      Workflows.stop_for_handoff!(ctx.tenant, ctx.prospect.id)
    end)

    assert {:error, :workflow_paused} =
             BrowserOps.authorize_token(
               request["authorization_token"],
               request["action_attempt_id"]
             )

    send(worker_pid, :authorization_denied)
    assert {:error, {:failed_safe, "mutation_authorization_denied:409"}} = Task.await(task)

    state = Workflows.get_state(ctx.tenant, ctx.prospect.id)
    assert state.owner_type == "human"
    assert state.stage == "handed_off"
  end

  defp dispatch(ctx, account, key) do
    BrowserOps.dispatch(
      ctx.tenant,
      account,
      ctx.campaign,
      ctx.prospect,
      :follow,
      %{profile_url: ctx.prospect.linkedin_url},
      dispatch_opts(ctx, key)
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

  defp success_response(ctx, value) do
    assignment = LinkedIn.proxy_assignment(ctx.tenant, ctx.account)

    %{
      "outcome" => "succeeded",
      "external_evidence" => %{
        "mutation_attempted" => true,
        "egress_ip" => assignment.verified_egress_ip,
        "egress_timezone" => ctx.account.timezone,
        "proxy_fingerprint" => assignment.verified_fingerprint,
        "connection_version" => ctx.account.connection_version
      },
      "storage_state" => storage_state(value)
    }
  end

  defp dispatch_opts(ctx, key, extra \\ []) do
    [
      idempotency_key: key,
      workflow_lock_version: ctx.state.lock_version,
      workflow_owner: ctx.state.owner_type,
      workflow_stage: ctx.state.stage,
      campaign_id: ctx.campaign.id,
      linkedin_account_id: ctx.account.id,
      campaign_version: ctx.campaign.authorization_version,
      prospect_version: ctx.prospect.safety_version,
      connection_version: ctx.account.connection_version,
      execute_before: DateTime.add(DateTime.utc_now(), 300, :second)
    ] ++ extra
  end

  defp storage_state(value) do
    %{
      "cookies" => [%{"name" => "li_at", "value" => value, "domain" => ".linkedin.com"}],
      "origins" => []
    }
  end

  defp open_timezone do
    Enum.find(
      [
        "Pacific/Kiritimati",
        "Pacific/Auckland",
        "Asia/Tokyo",
        "Asia/Dubai",
        "Etc/UTC",
        "America/New_York",
        "America/Los_Angeles",
        "Pacific/Honolulu"
      ],
      fn timezone -> match?({:open, _deadline}, Nerve.Scheduler.Window.decision(timezone)) end
    ) || raise "no account timezone is currently inside the business window"
  end
end
