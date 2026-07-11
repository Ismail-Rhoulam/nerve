defmodule Nerve.Repo.Migrations.CreateProxyAssignments do
  use Ecto.Migration

  # Self-hosted proxy control plane (.docs/06): the per-user IP assignment layer.
  # Maps a tenant → its dedicated residential proxy endpoint (never shared), tracks
  # ownership + provider ref + per-tenant usage metering. The endpoint carries
  # credentials, so it is encrypted at rest. Plane A, forced RLS.
  def up do
    create table(:proxy_assignments, primary_key: false) do
      add :tenant_id, :uuid, primary_key: true, null: false
      add :proxy_url, :binary, null: false
      add :provider_ref, :text
      add :status, :text, null: false, default: "active"
      add :request_count, :integer, null: false, default: 0
      add :last_used_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    execute "ALTER TABLE proxy_assignments ENABLE ROW LEVEL SECURITY",
            "ALTER TABLE proxy_assignments DISABLE ROW LEVEL SECURITY"

    execute "ALTER TABLE proxy_assignments FORCE ROW LEVEL SECURITY",
            "ALTER TABLE proxy_assignments NO FORCE ROW LEVEL SECURITY"

    execute """
            CREATE POLICY tenant_isolation ON proxy_assignments
              FOR ALL
              USING      (tenant_id = current_setting('app.current_tenant', true)::uuid)
              WITH CHECK (tenant_id = current_setting('app.current_tenant', true)::uuid)
            """,
            "DROP POLICY tenant_isolation ON proxy_assignments"

    execute "GRANT SELECT, INSERT, UPDATE, DELETE ON proxy_assignments TO nerve_app",
            "REVOKE ALL ON proxy_assignments FROM nerve_app"
  end

  def down, do: drop(table(:proxy_assignments))
end
