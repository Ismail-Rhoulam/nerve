defmodule Nerve.MVPJourneyTest do
  @moduledoc """
  End-to-end MVP journey over the real contexts.

  This test is intentionally broad: it proves the product loop works from ICP and
  signal discovery through Fit/Warmth, workflow, human approval, message dispatch,
  buying-intent reply, and CRM sync.
  """
  use Nerve.DataCase, async: false

  alias Nerve.{
    Discovery,
    Events,
    Operations,
    Outreach,
    Pilot,
    Prospects,
    Scoring,
    Targeting,
    Workflows
  }

  @epoch ~U[2000-01-01 00:00:00Z]

  setup do
    parent = self()
    stub_scoring()
    stub_discovery()
    stub_browser(parent)

    tenant = tenant_fixture(%{name: "MVP Journey"})
    user = user_fixture(tenant, %{role: "admin"})

    %{tenant: tenant, user: user}
  end

  test "ICP signal becomes an approved outreach, SQL, and CRM-synced lead", %{
    tenant: tenant,
    user: user
  } do
    {:ok, icp} =
      Targeting.create_icp(tenant, %{
        name: "B2B growth leaders",
        targeting: %{
          "titles" => ["Head of Growth", "Growth Lead"],
          "seniority" => "director",
          "industries" => ["SaaS"],
          "geos" => ["Morocco", "France"],
          "company_size_bands" => ["51-200", "201-500"]
        },
        signals: %{
          "post_urls" => ["https://www.linkedin.com/posts/founder-growth-signal"],
          "account_urls" => ["https://www.linkedin.com/company/acme-saas"],
          "topics" => ["pipeline automation"]
        },
        daily_source_cap: 10
      })

    assert Targeting.readiness(icp).ready
    assert Discovery.source_jobs(icp) != []

    assert {:ok, %{imported: 1, skipped: 0}} = Discovery.run(tenant, icp)

    [prospect] = Prospects.list(tenant)
    assert prospect.full_name == "Rania Belkadi"
    assert prospect.fit_score == 86
    assert prospect.fit_band == "priority"
    assert prospect.fit_features["source"] == "linkedin_signal"

    snapshot = Operations.snapshot(tenant)
    assert snapshot.action_queue_count == 1
    assert snapshot.pending_reviews_count == 0

    assert {:ok, _state} = Workflows.start_from_queue(tenant, prospect)
    allow_workflow_server_stubs(prospect.id)

    assert step(tenant, prospect.id) == "like"
    assert step(tenant, prospect.id) == "connect"
    assert step(tenant, prospect.id) == "wait_warmth"

    prospect = Prospects.get!(tenant, prospect.id)
    assert prospect.connection_sent_at
    refute prospect.connected

    assert {:ok, %{prospect: warm, eligible: true}} =
             Pilot.log_inbound(tenant, prospect, "connection_accepted")

    assert warm.connected
    assert warm.warmth_score == 58
    assert Scoring.outreach_eligible?(warm)

    assert step(tenant, prospect.id) == "outreach"
    assert step(tenant, prospect.id) == "outreach"

    paused = Workflows.get_state(tenant, prospect.id)
    assert paused.paused
    assert paused.paused_reason == "awaiting_message_approval"
    assert paused.pending_draft_id

    snapshot = Operations.snapshot(tenant)
    assert snapshot.pending_reviews_count == 1
    assert Enum.any?(snapshot.blockers, &(&1.kind == :approval))

    draft = Outreach.get_draft!(tenant, paused.pending_draft_id)

    approved_body =
      "Hi Rania, your recent pipeline automation post stood out. Open to compare notes?"

    {:ok, approved} =
      Outreach.approve_draft(tenant, draft.id, %{"body" => approved_body}, user.id)

    assert Workflows.resume_after_approval(tenant, prospect.id, approved) in [:ok, :ignore]
    assert step(tenant, prospect.id) == "done"

    assert_receive {:browser_execute,
                    %{
                      "action" => "message",
                      "params" => %{"message_body" => ^approved_body}
                    }}

    dispatched = Outreach.get_draft!(tenant, draft.id)
    assert dispatched.status == "dispatched"
    assert Events.count_since(tenant, "message_sent", @epoch) == 1

    prospect = Prospects.get!(tenant, prospect.id)

    assert {:ok, :buying_intent} =
             Outreach.record_reply(
               tenant,
               prospect,
               dispatched,
               "Can we discuss pricing and book a demo next week?"
             )

    sql = Prospects.get!(tenant, prospect.id)
    assert sql.status == "sql"
    assert sql.crm_sync_status == "pending"

    assert_enqueued(
      worker: Nerve.CRM.SyncWorker,
      args: %{tenant_id: tenant.id, prospect_id: prospect.id}
    )

    assert :ok =
             perform_job(Nerve.CRM.SyncWorker, %{
               tenant_id: tenant.id,
               prospect_id: prospect.id
             })

    synced = Prospects.get!(tenant, prospect.id)
    assert synced.crm_sync_status == "synced"
    assert synced.external_crm_ref =~ "MOC-"

    metrics = Pilot.funnel_metrics(tenant, @epoch)
    assert metrics.suspects_imported == 1
    assert metrics.connections_sent == 1
    assert metrics.connections_accepted == 1
    assert metrics.messages_sent == 1
    assert metrics.replies == 1
    assert metrics.sqls == 1

    snapshot = Operations.snapshot(tenant)
    assert snapshot.crm_queue_count == 0
    assert [activity] = snapshot.crm_activity
    assert activity.result == "synced"
  end

  defp step(tenant, prospect_id) do
    state = Workflows.get_state(tenant, prospect_id)
    prospect = Prospects.get!(tenant, prospect_id)
    :ok = Workflows.run_step(tenant, prospect, state)
    Workflows.get_state(tenant, prospect_id).stage
  end

  defp allow_workflow_server_stubs(prospect_id) do
    [{pid, _value}] = Registry.lookup(Nerve.Workflows.Registry, prospect_id)
    :ok = Req.Test.allow(Nerve.PIIGate, self(), pid)
  end

  defp stub_scoring do
    Req.Test.stub(Nerve.Scoring.Client, fn conn ->
      case conn.request_path do
        "/score/fit" ->
          Req.Test.json(conn, %{
            "fit_score" => 86,
            "band" => "priority",
            "contributions" => %{
              "role_match" => 25,
              "company_size_in_band" => 15,
              "industry_match" => 15,
              "geo_lang_match" => 10,
              "activity_level" => 15,
              "intent_signals" => 6
            }
          })

        "/score/warmth" ->
          Req.Test.json(conn, %{
            "warmth_score" => 58,
            "decay_applied" => 0,
            "eligible" => true,
            "priority" => true
          })
      end
    end)
  end

  defp stub_discovery do
    Req.Test.stub(Nerve.Discovery.Client, fn conn ->
      Req.Test.json(conn, %{
        "ok" => true,
        "candidates" => [
          %{
            "linkedin_url" => "https://www.linkedin.com/in/rania-belkadi",
            "full_name" => "Rania Belkadi",
            "headline" => "SaaS growth leader building pipeline automation",
            "title" => "Head of Growth",
            "company" => "Atlas RevOps",
            "location" => "Casablanca, Morocco",
            "signal" => %{
              "type" => "commented",
              "source_url" => "https://www.linkedin.com/posts/founder-growth-signal",
              "detail" => "Asked about outbound timing and handoff quality"
            }
          }
        ],
        "next_cursor" => nil
      })
    end)
  end

  defp stub_browser(parent) do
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
  end
end
