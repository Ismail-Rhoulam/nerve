defmodule Nerve.Repo.Migrations.AddVersionedIcpAndProspectIntelligence do
  use Ecto.Migration

  def up do
    alter table(:icps) do
      add :profile_id, :uuid
      add :version, :integer, null: false, default: 1
      add :active, :boolean, null: false, default: true
      add :fit_weights, :map, null: false, default: %{}
      add :fit_threshold, :integer, null: false, default: 70
      add :exclusions, :map, null: false, default: %{}
    end

    # `icps` is FORCE RLS and this migration runs as nerve_owner (NOSUPERUSER
    # NOBYPASSRLS), so the owner is itself subject to the tenant_isolation policy.
    # No `app.current_tenant` GUC is set during a migration, so a data-carrying
    # UPDATE would fail the policy the moment any icps row exists (the upgrade path).
    # Lift FORCE for this owner-only backfill, then restore it — the final RLS
    # posture is unchanged (RLS stays ENABLEd; nerve_app is never exempt).
    execute "ALTER TABLE icps NO FORCE ROW LEVEL SECURITY"
    execute "UPDATE icps SET profile_id = id, active = (status = 'active') WHERE profile_id IS NULL"
    execute "ALTER TABLE icps FORCE ROW LEVEL SECURITY"
    execute "ALTER TABLE icps ALTER COLUMN profile_id SET NOT NULL"

    create unique_index(:icps, [:tenant_id, :profile_id, :version])

    create unique_index(:icps, [:tenant_id, :profile_id],
             where: "active = true",
             name: :icps_one_active_version
           )

    alter table(:prospects) do
      add :fit_icp_id, references(:icps, type: :uuid, on_delete: :nilify_all)
      add :fit_icp_version, :integer
      add :fit_threshold, :integer
    end

    create index(:prospects, [:tenant_id, :fit_icp_id])

    create table(:prospect_intelligence, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :prospect_id, references(:prospects, type: :uuid, on_delete: :delete_all), null: false
      add :fact_type, :text, null: false
      add :fact_data, :map, null: false, default: %{}
      add :source_type, :text, null: false
      add :source_url, :binary
      add :captured_at, :utc_datetime_usec, null: false
      add :fresh_until, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:prospect_intelligence, [:tenant_id, :prospect_id])
    create index(:prospect_intelligence, [:tenant_id, :prospect_id, :fact_type])

    execute "ALTER TABLE prospect_intelligence ENABLE ROW LEVEL SECURITY",
            "ALTER TABLE prospect_intelligence DISABLE ROW LEVEL SECURITY"

    execute "ALTER TABLE prospect_intelligence FORCE ROW LEVEL SECURITY",
            "ALTER TABLE prospect_intelligence NO FORCE ROW LEVEL SECURITY"

    execute """
            CREATE POLICY tenant_isolation ON prospect_intelligence
              FOR ALL
              USING      (tenant_id = current_setting('app.current_tenant', true)::uuid)
              WITH CHECK (tenant_id = current_setting('app.current_tenant', true)::uuid)
            """,
            "DROP POLICY tenant_isolation ON prospect_intelligence"

    execute "GRANT SELECT, INSERT, UPDATE, DELETE ON prospect_intelligence TO nerve_app",
            "REVOKE ALL ON prospect_intelligence FROM nerve_app"
  end

  def down do
    drop table(:prospect_intelligence)

    alter table(:prospects) do
      remove :fit_icp_id
      remove :fit_icp_version
      remove :fit_threshold
    end

    alter table(:icps) do
      remove :profile_id
      remove :version
      remove :active
      remove :fit_weights
      remove :fit_threshold
      remove :exclusions
    end
  end
end
