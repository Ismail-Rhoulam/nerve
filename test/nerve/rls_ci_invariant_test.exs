defmodule Nerve.RLSCIInvariantTest do
  @moduledoc """
  Governance-by-architecture (.docs/03): a Plane A table (one carrying `tenant_id`)
  without ENABLE+FORCE RLS and a tenant-isolation policy is a BUILD FAILURE. This
  test is that gate. It also asserts the connecting role cannot bypass RLS.
  """
  use Nerve.DataCase, async: false

  @doc false
  defp query!(sql, params \\ []), do: Repo.query!(sql, params)

  test "every Plane A table (has tenant_id) has RLS enabled AND forced" do
    %{rows: rows} =
      query!("""
      SELECT c.relname, c.relrowsecurity, c.relforcerowsecurity
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace AND n.nspname = 'public'
      WHERE c.relkind = 'r'
        AND EXISTS (
          SELECT 1 FROM information_schema.columns col
          WHERE col.table_schema = 'public'
            AND col.table_name = c.relname
            AND col.column_name = 'tenant_id'
        )
      """)

    assert rows != [], "expected at least one Plane A table (prospects, users, …)"

    for [table, enabled, forced] <- rows do
      assert enabled, "Plane A table #{table} does not ENABLE row level security"
      assert forced, "Plane A table #{table} does not FORCE row level security (the lynchpin)"
    end
  end

  test "every Plane A table has a tenant_isolation policy" do
    %{rows: tables} =
      query!("""
      SELECT c.relname
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace AND n.nspname = 'public'
      WHERE c.relkind = 'r'
        AND EXISTS (
          SELECT 1 FROM information_schema.columns col
          WHERE col.table_schema='public' AND col.table_name=c.relname AND col.column_name='tenant_id'
        )
      """)

    for [table] <- tables do
      %{rows: policies} =
        query!("SELECT policyname FROM pg_policies WHERE schemaname='public' AND tablename=$1", [
          table
        ])

      names = List.flatten(policies)
      assert "tenant_isolation" in names, "#{table} is missing the tenant_isolation policy"
    end
  end

  test "the application role cannot bypass RLS and is not a superuser" do
    %{rows: [[superuser]]} = query!("SELECT current_setting('is_superuser')")
    assert superuser == "off", "tests/app must not run as a superuser (RLS would be bypassed)"

    %{rows: [[bypass]]} =
      query!("SELECT rolbypassrls FROM pg_roles WHERE rolname = current_user")

    refute bypass, "the application role must never have BYPASSRLS"
  end
end
