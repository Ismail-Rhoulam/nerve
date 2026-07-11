defmodule Nerve.Repo.Migrations.CreateICPs do
  use Ecto.Migration

  # The ICP a tenant defines at onboarding — the input to suspect discovery. It has
  # two halves: `targeting` (the Fit filters: titles, seniority, size bands, industries,
  # geos, languages) and `signals` (where to FIND people: seed posts/accounts to harvest
  # engagers from, topics, intent triggers). Plane A, forced RLS. `sourcing_session_id`
  # is the SEPARATE sourcing identity — never the warming account (.docs/06).
  def up do
    create table(:icps, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :name, :text, null: false
      add :status, :text, null: false, default: "active"
      add :targeting, :map, null: false, default: %{}
      add :signals, :map, null: false, default: %{}
      add :daily_source_cap, :integer, null: false, default: 25
      add :sourcing_session_id, :text
      add :last_sourced_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:icps, [:tenant_id])
    create index(:icps, [:tenant_id, :status])

    execute "ALTER TABLE icps ENABLE ROW LEVEL SECURITY",
            "ALTER TABLE icps DISABLE ROW LEVEL SECURITY"

    execute "ALTER TABLE icps FORCE ROW LEVEL SECURITY",
            "ALTER TABLE icps NO FORCE ROW LEVEL SECURITY"

    execute """
            CREATE POLICY tenant_isolation ON icps
              FOR ALL
              USING      (tenant_id = current_setting('app.current_tenant', true)::uuid)
              WITH CHECK (tenant_id = current_setting('app.current_tenant', true)::uuid)
            """,
            "DROP POLICY tenant_isolation ON icps"

    execute "GRANT SELECT, INSERT, UPDATE, DELETE ON icps TO nerve_app",
            "REVOKE ALL ON icps FROM nerve_app"
  end

  def down, do: drop(table(:icps))
end
