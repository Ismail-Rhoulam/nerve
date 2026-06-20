defmodule Nerve.DataCase do
  @moduledoc """
  Test case for data-layer tests. Runs against the `nerve_app` role so RLS is
  actually enforced (a superuser/BYPASSRLS role would make the isolation tests
  meaningless). The sandbox wraps each test in a transaction; tenant context is
  set transaction-locally inside `Nerve.Repo.with_tenant/2`.
  """
  use ExUnit.CaseTemplate

  using do
    quote do
      use Oban.Testing, repo: Nerve.Repo

      alias Nerve.Repo
      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Nerve.DataCase
      import Nerve.Fixtures
    end
  end

  setup tags do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Nerve.Repo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    # Default the gate to "pass" so data tests don't need the Python sidecar.
    stub_pii_gate_pass()
    :ok
  end

  @doc "Stubs the PII Gate sidecar to accept any record (data tests don't exercise NER)."
  def stub_pii_gate_pass do
    Req.Test.stub(Nerve.PIIGate, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"record" => record} = Jason.decode!(body)
      Req.Test.json(conn, %{"ok" => true, "record" => record})
    end)
  end

  @doc "Stubs the PII Gate to reject every record (to test fail-closed behavior)."
  def stub_pii_gate_reject(reason \\ "blocked") do
    Req.Test.stub(Nerve.PIIGate, fn conn ->
      conn
      |> Plug.Conn.put_status(422)
      |> Req.Test.json(%{"ok" => false, "reason" => reason})
    end)
  end

  @doc "Converts changeset errors into a `%{field => [messages]}` map."
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
