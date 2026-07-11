defmodule Nerve.CRMHubSpotAdapterTest do
  use Nerve.DataCase, async: false

  alias Nerve.{CRM, Prospects}

  setup do
    previous = Application.get_env(:nerve, Nerve.CRM)

    Application.put_env(:nerve, Nerve.CRM,
      provider: "hubspot",
      adapter: Nerve.CRM.HubSpotAdapter,
      hubspot: [api_base: "https://api.hubapi.test", api_token: "test-token"]
    )

    on_exit(fn -> Application.put_env(:nerve, Nerve.CRM, previous) end)

    tenant = tenant_fixture()
    prospect = prospect_fixture(tenant, %{full_name: "Jane Signal"})

    %{tenant: tenant, prospect: prospect}
  end

  test "test_connection checks HubSpot credentials with a read-only request" do
    Req.Test.stub(Nerve.CRM.HubSpotAdapter, fn conn ->
      assert conn.method == "GET"
      assert conn.request_path == "/crm/v3/objects/contacts"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer test-token"]

      Req.Test.json(conn, %{"results" => []})
    end)

    assert {:ok, result} = CRM.test_connection()
    assert result.provider == "hubspot"
    assert result.credential_status == :configured
    assert result.status == :ok
    assert result.message == "HubSpot API reachable."
  end

  test "creates a HubSpot contact when the prospect has no CRM ref or email match", %{
    tenant: tenant,
    prospect: prospect
  } do
    Req.Test.stub(Nerve.CRM.HubSpotAdapter, fn conn ->
      assert conn.method == "POST"
      assert conn.request_path == "/crm/v3/objects/contacts"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer test-token"]

      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert %{"properties" => properties} = Jason.decode!(body)
      assert properties["firstname"] == "Jane"
      assert properties["lastname"] == "Signal"
      assert properties["company"] == "Acme"
      assert properties["jobtitle"] == "Head of Growth"
      assert properties["lifecyclestage"] == "salesqualifiedlead"

      Req.Test.json(conn, %{"id" => "hubspot-101"})
    end)

    {:ok, sql} = Prospects.mark_sql_handoff(tenant, prospect, %{"crm_system" => "hubspot"})

    assert {:ok, synced} = CRM.sync_prospect(tenant, sql, %{"source" => "operator"})

    assert synced.crm_sync_status == "synced"
    assert synced.external_crm_ref == "hubspot-101"
  end

  test "updates an existing HubSpot contact when external_crm_ref is present", %{
    tenant: tenant,
    prospect: prospect
  } do
    Req.Test.stub(Nerve.CRM.HubSpotAdapter, fn conn ->
      assert conn.method == "PATCH"
      assert conn.request_path == "/crm/v3/objects/contacts/hubspot-202"

      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert %{"properties" => %{"firstname" => "Jane"}} = Jason.decode!(body)

      Req.Test.json(conn, %{"id" => "hubspot-202"})
    end)

    {:ok, sql} =
      Prospects.mark_sql_handoff(tenant, prospect, %{
        "crm_system" => "hubspot",
        "external_crm_ref" => "hubspot-202"
      })

    assert {:ok, synced} = CRM.sync_prospect(tenant, sql, %{"source" => "operator"})

    assert synced.crm_sync_status == "synced"
    assert synced.external_crm_ref == "hubspot-202"
  end

  test "searches HubSpot by email before creating duplicates", %{tenant: tenant} do
    prospect =
      prospect_fixture(tenant, %{
        full_name: "Lina Reply",
        email: "lina@example.com",
        linkedin_url: "https://www.linkedin.com/in/lina-#{System.unique_integer([:positive])}/"
      })

    Req.Test.stub(Nerve.CRM.HubSpotAdapter, fn conn ->
      case {conn.method, conn.request_path} do
        {"POST", "/crm/v3/objects/contacts/search"} ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)

          assert %{"filterGroups" => [%{"filters" => [%{"value" => "lina@example.com"}]}]} =
                   Jason.decode!(body)

          Req.Test.json(conn, %{"results" => [%{"id" => "hubspot-303"}]})

        {"PATCH", "/crm/v3/objects/contacts/hubspot-303"} ->
          Req.Test.json(conn, %{"id" => "hubspot-303"})
      end
    end)

    {:ok, sql} = Prospects.mark_sql_handoff(tenant, prospect, %{"crm_system" => "hubspot"})

    assert {:ok, synced} = CRM.sync_prospect(tenant, sql, %{"source" => "operator"})
    assert synced.external_crm_ref == "hubspot-303"
  end

  test "records a failed sync when HubSpot credentials are missing", %{
    tenant: tenant,
    prospect: prospect
  } do
    Application.put_env(:nerve, Nerve.CRM,
      provider: "hubspot",
      adapter: Nerve.CRM.HubSpotAdapter,
      hubspot: [api_base: "https://api.hubapi.test", api_token: nil]
    )

    assert {:error, result} = CRM.test_connection()
    assert result.credential_status == :missing
    assert result.status == :error
    assert result.message == "Missing hubspot credentials"

    {:ok, sql} = Prospects.mark_sql_handoff(tenant, prospect, %{"crm_system" => "hubspot"})

    assert {:error, {:sync_failed, failed}} = CRM.sync_prospect(tenant, sql)
    assert failed.crm_sync_status == "failed"
    assert failed.crm_sync_error == "Missing hubspot credentials"
  end
end
