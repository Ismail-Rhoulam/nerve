defmodule NerveWeb.ConnCase do
  @moduledoc "Test case for Phoenix controller and LiveView tests."
  use ExUnit.CaseTemplate

  using do
    quote do
      @endpoint NerveWeb.Endpoint

      use NerveWeb, :verified_routes

      import Phoenix.ConnTest
      import Phoenix.LiveViewTest
      import Plug.Conn
      import Nerve.Fixtures
      import NerveWeb.ConnCase
    end
  end

  setup tags do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Nerve.Repo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    stub_pii_gate_pass()

    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  def log_in_user(conn, tenant, user) do
    token = Nerve.Accounts.generate_user_session_token(tenant, user)

    conn
    |> Phoenix.ConnTest.init_test_session(%{
      user_token: token,
      tenant_id: tenant.id,
      live_socket_id: "users_sessions:#{Base.url_encode64(token)}"
    })
  end

  def stub_pii_gate_pass do
    Req.Test.stub(Nerve.PIIGate, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"record" => record} = Jason.decode!(body)
      Req.Test.json(conn, %{"ok" => true, "record" => record})
    end)
  end
end
