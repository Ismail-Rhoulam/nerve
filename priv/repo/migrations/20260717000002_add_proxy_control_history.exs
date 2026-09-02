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

    # Existing encrypted account proxy credentials cannot be silently discarded.
    # Preserve them in an account-scoped assignment, quarantine the route, and
    # fence every affected account until an operator provisions and verifies a
    # provider-managed route.
    execute("""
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

    execute("""
    INSERT INTO proxy_assignment_history (
      id, tenant_id, linkedin_account_id, provider_ref, credential_version,
      status, inserted_at
    )
    SELECT gen_random_uuid(), tenant_id, id, 'legacy_import', 1, 'quarantined', now()
    FROM linkedin_accounts
    WHERE proxy_url IS NOT NULL
    """)

    execute("""
    UPDATE linkedin_accounts
    SET proxy_url = NULL,
        status = 'paused',
        health_status = 'unknown',
        pause_reason = 'proxy_migration_reverification_required',
        paused_at = now(),
        connection_version = connection_version + 1,
        updated_at = now()
    WHERE proxy_url IS NOT NULL
    """)
  end

  def down do
    drop table(:proxy_assignment_history)

    alter table(:proxy_assignments) do
      remove :credential_version
    end
  end
end
