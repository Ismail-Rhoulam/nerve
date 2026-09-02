defmodule Nerve.LinkedInTest do
  use Nerve.DataCase, async: false

  alias Nerve.LinkedIn
  alias Nerve.LinkedIn.{LinkedInAccount, ProxyAssignmentHistory, ProxyControl}
  alias Nerve.Notifications.Delivery
  alias Nerve.Tenancy

  setup do
    %{tenant: tenant_fixture()}
  end

  test "stores session material encrypted and ignores raw account proxy credentials", %{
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
    assert loaded.proxy_url == nil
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
    assert raw_proxy == nil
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
    refute Map.has_key?(errors, :proxy_url)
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
      assert {:ok, proxy_url} = LinkedIn.proxy_endpoint(tenant, account.id)
      assert request["proxy_url"] == proxy_url

      Req.Test.json(conn, %{
        "ok" => true,
        "session_health" => "ok",
        "authenticated_profile_url" => account.profile_url,
        "profile_identifier" => "founder-validation",
        "egress_ip" => "203.0.113.20",
        "egress_timezone" => "Etc/UTC",
        "egress_country" => "US",
        "proxy_fingerprint" => String.duplicate("b", 64),
        "connection_version" => account.connection_version,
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
    assert errors.health_status
  end

  test "rejects a second active account using the same observed egress IP", %{tenant: tenant} do
    first = unverified_account(tenant, "first", "http://first:secret@proxy.example:8000")
    second = unverified_account(tenant, "second", "http://second:secret@proxy.example:8000")

    stub_validation(first, %{
      "egress_ip" => "203.0.113.88",
      "proxy_fingerprint" => String.duplicate("a", 64)
    })

    assert {:ok, %{status: "active"}} = LinkedIn.validate_account(tenant, first)

    stub_validation(second, %{
      "egress_ip" => "203.0.113.88",
      "proxy_fingerprint" => String.duplicate("b", 64)
    })

    assert {:ok, %{status: "paused"}} = LinkedIn.validate_account(tenant, second)
    reloaded = LinkedIn.get_account!(tenant, second.id)
    assert reloaded.status == "paused"
    assert reloaded.pause_reason == "connection_verification_persistence_failed"
    refute LinkedIn.proxy_assignment(tenant, reloaded).verified_egress_ip
  end

  test "pilot verification proves two distinct routes remain stable across rounds", %{
    tenant: tenant
  } do
    first = unverified_account(tenant, "pilot-first", "unused")
    second = unverified_account(tenant, "pilot-second", "unused")

    routes = %{
      first.id => {first, "203.0.113.10", String.duplicate("a", 64)},
      second.id => {second, "203.0.113.11", String.duplicate("b", 64)}
    }

    Req.Test.stub(Nerve.LinkedIn.SessionClient, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      request = Jason.decode!(body)
      {account, ip, fingerprint} = Map.fetch!(routes, request["linkedin_account_id"])

      Req.Test.json(conn, %{
        "ok" => true,
        "session_health" => "ok",
        "authenticated_profile_url" => account.profile_url,
        "profile_identifier" => profile_identifier(account.profile_url),
        "egress_ip" => ip,
        "egress_timezone" => account.timezone,
        "egress_country" => "MA",
        "proxy_fingerprint" => fingerprint,
        "connection_version" => account.connection_version,
        "storage_state" => %{"cookies" => [], "origins" => []}
      })
    end)

    assert {:ok, %{rounds: 2, accounts: evidence}} =
             LinkedIn.verify_pilot_egress(tenant, [first.id, second.id], 2)

    assert length(evidence) == 2
    assert evidence |> Enum.map(& &1.egress_ref) |> Enum.uniq() |> length() == 2
    refute Enum.any?(evidence, &Map.has_key?(&1, :egress_ip))
  end

  test "populated legacy proxy upgrade preserves evidence and fences the account", %{
    tenant: tenant
  } do
    user = user_fixture(tenant, %{role: "admin"})

    {:ok, account} =
      LinkedIn.create_account(tenant, %{
        name: "Legacy active account",
        profile_url: "https://www.linkedin.com/in/legacy-proxy-account/",
        session_state: ~s({"cookies":[],"origins":[]}),
        timezone: "Etc/UTC",
        status: "active",
        health_status: "healthy"
      })

    legacy_url = "http://legacy-user:legacy-secret@proxy.example.com:8000"

    Tenancy.with_tenant(tenant, fn ->
      Repo.update_all(LinkedInAccount, set: [proxy_url: legacy_url])

      Repo.query!("""
      INSERT INTO proxy_assignments (
        linkedin_account_id, tenant_id, proxy_url, provider_ref, credential_version,
        status, request_count, inserted_at, updated_at
      )
      SELECT id, tenant_id, proxy_url, 'legacy_import', 1, 'failed', 0, now(), now()
      FROM linkedin_accounts
      WHERE proxy_url IS NOT NULL
      ON CONFLICT (linkedin_account_id) DO UPDATE SET
        proxy_url = EXCLUDED.proxy_url,
        provider_ref = 'legacy_import',
        credential_version = 1,
        status = 'failed',
        updated_at = now()
      """)

      Repo.query!("""
      INSERT INTO proxy_assignment_history (
        id, tenant_id, linkedin_account_id, provider_ref, credential_version,
        status, inserted_at
      )
      SELECT gen_random_uuid(), tenant_id, id, 'legacy_import', 1, 'quarantined', now()
      FROM linkedin_accounts
      WHERE proxy_url IS NOT NULL
      """)

      Repo.query!("""
      UPDATE linkedin_accounts
      SET proxy_url = NULL,
          status = 'paused',
          health_status = 'unknown',
          pause_reason = 'proxy_route_reprovision_required',
          paused_at = now(),
          connection_version = connection_version + 1,
          updated_at = now()
      WHERE proxy_url IS NOT NULL
      """)

      Repo.query!("""
      INSERT INTO notification_deliveries (
        id, tenant_id, recipient_user_id, channel, status, attempts, kind,
        payload, idempotency_key, inserted_at, updated_at
      )
      SELECT gen_random_uuid(), account.tenant_id, users.id, 'in_app', 'pending', 0,
             'proxy_route_reprovision_required',
             jsonb_build_object('linkedin_account_id', account.id::text),
             'proxy-migration:' || account.id::text || ':' || users.id::text,
             now(), now()
      FROM linkedin_accounts AS account
      JOIN users ON users.tenant_id = account.tenant_id
      WHERE account.pause_reason = 'proxy_route_reprovision_required'
      ON CONFLICT DO NOTHING
      """)
    end)

    upgraded = LinkedIn.get_account!(tenant, account.id)
    assignment = LinkedIn.proxy_assignment(tenant, upgraded)

    assert upgraded.status == "paused"
    assert upgraded.health_status == "unknown"
    assert upgraded.pause_reason == "proxy_route_reprovision_required"
    assert upgraded.connection_version == account.connection_version + 1
    assert assignment.provider_ref == "legacy_import"
    assert assignment.status == "failed"
    assert assignment.proxy_url == legacy_url
    assert assignment.route_key == nil

    Tenancy.with_tenant(tenant, fn ->
      assert Repo.aggregate(ProxyAssignmentHistory, :count) == 1

      assert Repo.exists?(
               from delivery in Delivery,
                 where:
                   delivery.recipient_user_id == ^user.id and
                     delivery.kind == "proxy_route_reprovision_required"
             )

      assert %{rows: [[nil]]} =
               Repo.query!("SELECT proxy_url FROM linkedin_accounts WHERE id = $1", [
                 Ecto.UUID.dump!(account.id)
               ])
    end)
  end

  test "malformed browser validation responses never activate the account", %{tenant: tenant} do
    account = unverified_account(tenant, "strict", "http://strict:secret@proxy.example:8000")

    invalid_responses = [
      {:drop, "egress_ip"},
      {:drop, "storage_state"},
      %{"egress_ip" => "not-an-ip"},
      %{"proxy_fingerprint" => "short"},
      %{"egress_timezone" => "UTC"},
      %{"egress_country" => "morocco"},
      %{"authenticated_profile_url" => String.trim_trailing(account.profile_url, "/")},
      %{"storage_state" => %{"cookies" => "invalid", "origins" => []}},
      %{"connection_version" => account.connection_version + 1}
    ]

    Enum.each(invalid_responses, fn override ->
      stub_validation(account, override)
      assert {:ok, %{status: "paused"}} = LinkedIn.validate_account(tenant, account)
      assert LinkedIn.get_account!(tenant, account.id).status == "paused"
    end)
  end

  test "proxy control rejects unsupported providers and private destinations", %{tenant: tenant} do
    {:ok, account} = LinkedIn.create_account(tenant, %{name: "Controlled", timezone: "Etc/UTC"})

    assert {:error, :unsupported_proxy_provider} =
             LinkedIn.provision_proxy(tenant, account.id, "raw")

    previous = Application.get_env(:nerve, ProxyControl)
    on_exit(fn -> restore_proxy_config(previous) end)

    Application.put_env(:nerve, ProxyControl,
      route_secret: "unsafe-provider-test-secret",
      providers: %{
        "unsafe" => %{
          endpoint_template: "http://{account_id}:{route_key}@169.254.169.254:80",
          credential_version: 1,
          allow_private: false
        }
      }
    )

    assert {:error, :unsafe_proxy_destination} =
             LinkedIn.provision_proxy(tenant, account.id, "unsafe")
  end

  test "credential rotation fences stale assignments and preserves replacement history", %{
    tenant: tenant
  } do
    previous = Application.get_env(:nerve, ProxyControl)
    on_exit(fn -> restore_proxy_config(previous) end)
    {:ok, account} = LinkedIn.create_account(tenant, %{name: "Rotating", timezone: "Etc/UTC"})

    configure_provider(1)
    assert {:ok, first} = LinkedIn.provision_proxy(tenant, account.id, "pilot_gateway")
    assert first.credential_version == 1
    assert {:ok, first_endpoint} = LinkedIn.proxy_endpoint(tenant, account.id)
    assert first_endpoint =~ "https://#{account.id}:"
    assert first_endpoint =~ "@proxy.example.com:8443"

    configure_provider(2)
    assert {:error, :proxy_credentials_rotated} = LinkedIn.proxy_endpoint(tenant, account.id)
    assert {:ok, second} = LinkedIn.provision_proxy(tenant, account.id, "pilot_gateway")
    assert second.credential_version == 2

    history_count =
      Tenancy.with_tenant(tenant, fn ->
        import Ecto.Query

        Nerve.Repo.aggregate(
          from(history in ProxyAssignmentHistory,
            where: history.linkedin_account_id == ^account.id
          ),
          :count
        )
      end)

    assert history_count == 2
  end

  test "two accounts receive distinct deterministic and independently revocable proxy routes", %{
    tenant: tenant
  } do
    previous = Application.get_env(:nerve, ProxyControl)
    on_exit(fn -> restore_proxy_config(previous) end)
    configure_provider(1)

    {:ok, first_account} =
      LinkedIn.create_account(tenant, %{name: "Proxy A", timezone: "Etc/UTC"})

    {:ok, second_account} =
      LinkedIn.create_account(tenant, %{name: "Proxy B", timezone: "Etc/UTC"})

    assert {:ok, first_assignment} =
             LinkedIn.provision_proxy(tenant, first_account.id, "pilot_gateway")

    assert {:ok, second_assignment} =
             LinkedIn.provision_proxy(tenant, second_account.id, "pilot_gateway")

    assert first_assignment.route_key != second_assignment.route_key
    assert first_assignment.proxy_url != second_assignment.proxy_url
    assert {:ok, first_assignment.proxy_url} == LinkedIn.proxy_endpoint(tenant, first_account.id)

    assert {:ok, second_assignment.proxy_url} ==
             LinkedIn.proxy_endpoint(tenant, second_account.id)
  end

  defp unverified_account(tenant, suffix, _legacy_proxy_url) do
    {:ok, account} =
      LinkedIn.create_account(tenant, %{
        name: "Validation #{suffix}",
        profile_url: "https://www.linkedin.com/in/validation-#{suffix}/",
        session_state: ~s({"cookies":[],"origins":[]}),
        timezone: "Africa/Casablanca",
        locale: "fr-FR",
        status: "paused",
        health_status: "unknown"
      })

    {:ok, _assignment} = LinkedIn.provision_proxy(tenant, account.id, "managed_gateway")
    LinkedIn.get_account!(tenant, account.id)
  end

  defp stub_validation(account, override) do
    base = %{
      "ok" => true,
      "session_health" => "ok",
      "authenticated_profile_url" => account.profile_url,
      "profile_identifier" => profile_identifier(account.profile_url),
      "egress_ip" => "203.0.113.50",
      "egress_timezone" => account.timezone,
      "egress_country" => "MA",
      "proxy_fingerprint" => String.duplicate("c", 64),
      "connection_version" => account.connection_version,
      "storage_state" => %{"cookies" => [], "origins" => []}
    }

    response =
      case override do
        {:drop, key} -> Map.delete(base, key)
        attrs -> Map.merge(base, attrs)
      end

    Req.Test.stub(Nerve.LinkedIn.SessionClient, fn conn -> Req.Test.json(conn, response) end)
  end

  defp profile_identifier(profile_url) do
    profile_url
    |> URI.parse()
    |> Map.fetch!(:path)
    |> String.split("/", trim: true)
    |> List.last()
  end

  defp configure_provider(version) do
    Application.put_env(:nerve, ProxyControl,
      route_secret: "credential-rotation-test-secret",
      providers: %{
        "pilot_gateway" => %{
          endpoint_template: "https://{account_id}:{route_key}@proxy.example.com:8443",
          credential_version: version,
          allow_private: false
        }
      }
    )
  end

  defp restore_proxy_config(nil), do: Application.delete_env(:nerve, ProxyControl)
  defp restore_proxy_config(config), do: Application.put_env(:nerve, ProxyControl, config)
end
