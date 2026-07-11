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
               session_state: ~s({"cookies":[]}),
               proxy_url: "http://proxy-user:secret@proxy.example:8000",
               timezone: "Africa/Casablanca",
               warmup_started_on: ~D[2026-07-10]
             })

    loaded = LinkedIn.get_account!(tenant, account.id)
    assert loaded.session_state == ~s({"cookies":[]})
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
