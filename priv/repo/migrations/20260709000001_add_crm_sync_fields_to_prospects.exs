defmodule Nerve.Repo.Migrations.AddCrmSyncFieldsToProspects do
  use Ecto.Migration

  @crm_statuses ~w(not_started pending synced failed)

  def up do
    alter table(:prospects) do
      add :crm_system, :text, null: false, default: "unspecified"
      add :crm_sync_status, :text, null: false, default: "not_started"
      add :crm_sync_error, :text
      add :crm_synced_at, :utc_datetime_usec
    end

    execute "ALTER TABLE prospects NO FORCE ROW LEVEL SECURITY"
    execute "ALTER TABLE prospects DISABLE ROW LEVEL SECURITY"

    execute """
    UPDATE prospects
    SET crm_sync_status =
      CASE
        WHEN status = 'sql' AND external_crm_ref IS NOT NULL THEN 'synced'
        WHEN status = 'sql' THEN 'pending'
        ELSE 'not_started'
      END,
      crm_system =
      CASE
        WHEN status = 'sql' THEN 'hubspot'
        ELSE 'unspecified'
      END,
      crm_synced_at =
      CASE
        WHEN status = 'sql' AND external_crm_ref IS NOT NULL THEN COALESCE(last_event_at, updated_at)
        ELSE NULL
      END
    """

    execute "ALTER TABLE prospects ENABLE ROW LEVEL SECURITY"
    execute "ALTER TABLE prospects FORCE ROW LEVEL SECURITY"

    create constraint(:prospects, :prospects_crm_sync_status_in_catalog,
             check: "crm_sync_status IN (#{Enum.map_join(@crm_statuses, ",", &"'#{&1}'")})"
           )

    create index(:prospects, [:tenant_id, :crm_sync_status])
  end

  def down do
    drop_if_exists index(:prospects, [:tenant_id, :crm_sync_status])
    execute "ALTER TABLE prospects DROP CONSTRAINT IF EXISTS prospects_crm_sync_status_in_catalog"

    alter table(:prospects) do
      remove :crm_synced_at
      remove :crm_sync_error
      remove :crm_sync_status
      remove :crm_system
    end
  end
end
