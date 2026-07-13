defmodule Nerve.LinkedInTest do
  use Nerve.DataCase, async: false

  alias Nerve.LinkedIn
  alias Nerve.Tenancy

  setup do
    %{tenant: tenant_fixture()}
  end

  test "stores sensitive connection material encrypted and returns it to its tenant", %{
    tenant: tenant
  } do
    assert {:ok, account} =
             LinkedIn.create_account(tenant, %{
               name: "Founder account",
               profile_url: "https://www.linkedin.com/in/founder",
               session_state: ~s({"cookies":[],"origins":[]}),
               proxy_url: "http://proxy-user:secret@proxy.example:8000",
               timezone: "Africa/Casablanca",
               warmup_started_on: ~D[2026-07-10]
             })

    loaded = LinkedIn.get_account!(tenant, account.id)
    assert loaded.session_state == ~s({"cookies":[],"origins":[]})
    assert loaded.proxy_url == "http://proxy-user:secret@proxy.example:8000"
    assert loaded.status == "paused"
    assert loaded.health_status == "unknown"

    %{rows: [[raw_session, raw_proxy]]} =
      Tenancy.with_tenant(tenant, fn ->
        Repo.query!(
          "SELECT session_state, proxy_url FROM linkedin_accounts",
          []
        )
      end)

    refute raw_session == loaded.session_state
    refute raw_proxy == loaded.proxy_url
  end

  test "account state is isolated between tenants", %{tenant: tenant} do
    other = tenant_fixture()
    {:ok, account} = LinkedIn.create_account(tenant, %{name: "Primary", timezone: "Etc/UTC"})

    assert LinkedIn.list_accounts(other) == []
    assert_raise Ecto.NoResultsError, fn -> LinkedIn.get_account!(other, account.id) end
  end

  test "rejects an invalid timezone", %{tenant: tenant} do
    assert {:error, changeset} =
             LinkedIn.create_account(tenant, %{name: "Primary", timezone: "Mars/Olympus"})

    assert "is not a valid IANA timezone" in errors_on(changeset).timezone
  end

  test "rejects malformed connection material before persistence", %{tenant: tenant} do
    assert {:error, changeset} =
             LinkedIn.create_account(tenant, %{
               name: "Malformed",
               profile_url: "https://example.com/not-linkedin",
               session_state: ~s({"cookies":"not-a-list"}),
               proxy_url: "ftp://proxy.example:21",
               timezone: "Etc/UTC"
             })

    errors = errors_on(changeset)
    assert errors.profile_url
    assert errors.session_state
    assert errors.proxy_url
  end

  test "validation sends the exact encrypted database session to the browser contract", %{
    tenant: tenant
  } do
    submitted = %{
      "cookies" => [%{"name" => "li_at", "value" => "database-session"}],
      "origins" => []
    }

    account =
      linkedin_account_fixture(tenant, %{
        status: "paused",
        health_status: "unknown",
        profile_url: "https://www.linkedin.com/in/founder-validation/",
        session_state: Jason.encode!(submitted),
        timezone: "Etc/UTC"
      })

    Req.Test.stub(Nerve.LinkedIn.SessionClient, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)

      assert request["storage_state"] == submitted
      assert request["expected_profile_url"] == account.profile_url
      assert request["proxy_url"] == account.proxy_url

      Req.Test.json(conn, %{
        "ok" => true,
        "session_health" => "ok",
        "authenticated_profile_url" => account.profile_url,
        "profile_identifier" => "founder-validation",
        "egress_ip" => "203.0.113.20",
        "egress_timezone" => "Etc/UTC",
        "egress_country" => "US",
        "proxy_fingerprint" => String.duplicate("b", 64),
        "storage_state" => %{
          "cookies" => [%{"name" => "li_at", "value" => "refreshed-session"}],
          "origins" => []
        }
      })
    end)

    assert {:ok, validated} = LinkedIn.validate_account(tenant, account)
    assert validated.status == "active"

    assert Jason.decode!(validated.session_state)["cookies"] |> hd() |> Map.fetch!("value") ==
             "refreshed-session"

    assignment = LinkedIn.proxy_assignment(tenant, validated)
    assert assignment.verified_egress_ip == "203.0.113.20"
    assert assignment.verified_fingerprint == String.duplicate("b", 64)
    assert assignment.verified_at
  end

  test "fails closed when an account is activated without healthy connection material", %{
    tenant: tenant
  } do
    assert {:error, changeset} =
             LinkedIn.create_account(tenant, %{
               name: "Unsafe",
               timezone: "Etc/UTC",
               status: "active"
             })

    errors = errors_on(changeset)
    assert errors.session_state
    assert errors.proxy_url
    assert errors.health_status
  end
end
