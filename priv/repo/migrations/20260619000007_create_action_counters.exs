defmodule Nerve.Repo.Migrations.CreateActionCounters do
  use Ecto.Migration

  # Durable backing store for the ActionCap coordinator (.docs/05). Counters are
  # persisted so the 30/day + 20/week caps survive restarts — a week-long workflow
  # must never get a fresh budget on deploy. Plane A, forced RLS (per-tenant).
  def up do
    create table(:action_counters, primary_key: false) do
      add :tenant_id, :uuid, primary_key: true, null: false
      add :day, :date
      add :daily_count, :integer, null: false, default: 0
      add :week_start, :date
      add :weekly_conn_count, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end

    execute "ALTER TABLE action_counters ENABLE ROW LEVEL SECURITY",
            "ALTER TABLE action_counters DISABLE ROW LEVEL SECURITY"

    execute "ALTER TABLE action_counters FORCE ROW LEVEL SECURITY",
            "ALTER TABLE action_counters NO FORCE ROW LEVEL SECURITY"

    execute """
            CREATE POLICY tenant_isolation ON action_counters
              FOR ALL
              USING      (tenant_id = current_setting('app.current_tenant', true)::uuid)
              WITH CHECK (tenant_id = current_setting('app.current_tenant', true)::uuid)
            """,
            "DROP POLICY tenant_isolation ON action_counters"

    execute "GRANT SELECT, INSERT, UPDATE, DELETE ON action_counters TO nerve_app",
            "REVOKE ALL ON action_counters FROM nerve_app"
  end

  def down, do: drop(table(:action_counters))
end
