defmodule Nerve.Repo.Migrations.AddDispatchSafetyFoundations do
  use Ecto.Migration

  def up do
    alter table(:campaigns) do
      add :authorization_version, :bigint, null: false, default: 1
    end

    alter table(:prospects) do
      add :safety_version, :bigint, null: false, default: 1
    end

    alter table(:drafts) do
      add :authorization_version, :bigint, null: false, default: 1
    end

    alter table(:action_attempts) do
      add :prospect_id, :uuid
      add :workflow_lock_version, :bigint
      add :campaign_version, :bigint
      add :prospect_version, :bigint
      add :connection_version, :bigint
      add :approval_draft_id, :uuid
      add :approval_version, :bigint
      add :authorization_snapshot, :map, null: false, default: %{}
      add :reserved_at, :utc_datetime_usec
      add :execute_before, :utc_datetime_usec
    end

    execute("ALTER TABLE action_attempts ALTER COLUMN outcome SET DEFAULT 'reserved'")

    create index(:action_attempts, [:tenant_id, :prospect_id])
    create index(:action_attempts, [:tenant_id, :outcome, :dispatched_at])

    create table(:linkedin_action_reservations, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :linkedin_account_id, :uuid, null: false
      add :action_attempt_id, :uuid
      add :action_type, :text, null: false
      add :day, :date, null: false
      add :week_start, :date, null: false
      add :state, :text, null: false, default: "reserved"
      add :expires_at, :utc_datetime_usec, null: false
      add :released_at, :utc_datetime_usec
      add :consumed_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:linkedin_action_reservations, [:tenant_id, :linkedin_account_id, :day])
    create index(:linkedin_action_reservations, [:tenant_id, :state, :expires_at])

    create unique_index(:linkedin_action_reservations, [:action_attempt_id],
             where: "action_attempt_id IS NOT NULL"
           )

    execute("""
    ALTER TABLE linkedin_action_reservations
      ADD CONSTRAINT linkedin_action_reservations_account_tenant_fkey
      FOREIGN KEY (tenant_id, linkedin_account_id)
      REFERENCES linkedin_accounts (tenant_id, id)
      ON DELETE CASCADE
    """)

    execute("""
    ALTER TABLE linkedin_action_reservations
      ADD CONSTRAINT linkedin_action_reservations_attempt_fkey
      FOREIGN KEY (action_attempt_id)
      REFERENCES action_attempts (id)
      ON DELETE CASCADE
    """)

    execute("""
    ALTER TABLE linkedin_action_reservations
      ADD CONSTRAINT linkedin_action_reservations_state_check
      CHECK (state IN ('reserved', 'consumed', 'released', 'outcome_unknown'))
    """)

    execute("ALTER TABLE linkedin_action_reservations ENABLE ROW LEVEL SECURITY")
    execute("ALTER TABLE linkedin_action_reservations FORCE ROW LEVEL SECURITY")

    execute("""
    CREATE POLICY tenant_isolation ON linkedin_action_reservations
      FOR ALL
      USING      (tenant_id = current_setting('app.current_tenant', true)::uuid)
      WITH CHECK (tenant_id = current_setting('app.current_tenant', true)::uuid)
    """)

    execute("GRANT SELECT, INSERT, UPDATE, DELETE ON linkedin_action_reservations TO nerve_app")
  end

  def down do
    drop table(:linkedin_action_reservations)

    drop index(:action_attempts, [:tenant_id, :outcome, :dispatched_at])
    drop index(:action_attempts, [:tenant_id, :prospect_id])

    alter table(:action_attempts) do
      remove :execute_before
      remove :reserved_at
      remove :authorization_snapshot
      remove :approval_version
      remove :approval_draft_id
      remove :connection_version
      remove :prospect_version
      remove :campaign_version
      remove :workflow_lock_version
      remove :prospect_id
    end

    execute("ALTER TABLE action_attempts ALTER COLUMN outcome SET DEFAULT 'pending'")

    alter table(:drafts), do: remove(:authorization_version)
    alter table(:prospects), do: remove(:safety_version)
    alter table(:campaigns), do: remove(:authorization_version)
  end
end
