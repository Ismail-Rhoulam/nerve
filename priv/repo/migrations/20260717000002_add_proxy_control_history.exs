defmodule Nerve.Repo.Migrations.AddProxyControlHistory do
  use Ecto.Migration

  def up do
    alter table(:proxy_assignments) do
      add :credential_version, :bigint, null: false, default: 1
    end

    create table(:proxy_assignment_history, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :linkedin_account_id, :uuid, null: false
      add :provider_ref, :text, null: false
      add :credential_version, :bigint, null: false
      add :status, :text, null: false
      add :replaced_assignment_id, :uuid
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:proxy_assignment_history, [:tenant_id, :linkedin_account_id, :inserted_at])

    execute("""
    ALTER TABLE proxy_assignment_history
      ADD CONSTRAINT proxy_assignment_history_account_tenant_fkey
      FOREIGN KEY (tenant_id, linkedin_account_id)
      REFERENCES linkedin_accounts (tenant_id, id)
      ON DELETE CASCADE
    """)

    execute("""
    ALTER TABLE proxy_assignment_history
      ADD CONSTRAINT proxy_assignment_history_status_check
      CHECK (status IN ('assigned', 'replaced', 'quarantined'))
    """)

    execute("ALTER TABLE proxy_assignment_history ENABLE ROW LEVEL SECURITY")
    execute("ALTER TABLE proxy_assignment_history FORCE ROW LEVEL SECURITY")

    execute("""
    CREATE POLICY tenant_isolation ON proxy_assignment_history
      FOR ALL
      USING      (tenant_id = current_setting('app.current_tenant', true)::uuid)
      WITH CHECK (tenant_id = current_setting('app.current_tenant', true)::uuid)
    """)

    execute("GRANT SELECT, INSERT, UPDATE, DELETE ON proxy_assignment_history TO nerve_app")

    execute("UPDATE linkedin_accounts SET proxy_url = NULL")
  end

  def down do
    drop table(:proxy_assignment_history)

    alter table(:proxy_assignments) do
      remove :credential_version
    end
  end
end
