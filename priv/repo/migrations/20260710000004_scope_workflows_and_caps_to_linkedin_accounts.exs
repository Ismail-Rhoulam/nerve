defmodule Nerve.Repo.Migrations.ScopeWorkflowsAndCapsToLinkedinAccounts do
  use Ecto.Migration

  def up do
    create table(:linkedin_action_counters, primary_key: false) do
      add :linkedin_account_id, :uuid, primary_key: true
      add :tenant_id, :uuid, null: false
      add :day, :date
      add :daily_count, :integer, null: false, default: 0
      add :week_start, :date
      add :weekly_conn_count, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end

    create index(:linkedin_action_counters, [:tenant_id])

    execute """
    ALTER TABLE linkedin_action_counters
      ADD CONSTRAINT linkedin_action_counters_account_tenant_fkey
      FOREIGN KEY (tenant_id, linkedin_account_id)
      REFERENCES linkedin_accounts (tenant_id, id)
      ON DELETE CASCADE
    """

    execute "ALTER TABLE linkedin_action_counters ENABLE ROW LEVEL SECURITY"
    execute "ALTER TABLE linkedin_action_counters FORCE ROW LEVEL SECURITY"

    execute """
    CREATE POLICY tenant_isolation ON linkedin_action_counters
      FOR ALL
      USING      (tenant_id = current_setting('app.current_tenant', true)::uuid)
      WITH CHECK (tenant_id = current_setting('app.current_tenant', true)::uuid)
    """

    execute "GRANT SELECT, INSERT, UPDATE, DELETE ON linkedin_action_counters TO nerve_app"

    alter table(:workflow_states) do
      add :linkedin_account_id, :uuid
      add :campaign_id, :uuid
      add :conversation_id, :uuid
      add :owner_type, :text, null: false, default: "automation"
      add :action_generation, :integer, null: false, default: 0
      add :current_action_attempt_id, :uuid
      add :target_intelligence_id, :uuid
      add :lock_version, :integer, null: false, default: 1
    end

    create index(:workflow_states, [:tenant_id, :linkedin_account_id])
    create index(:workflow_states, [:tenant_id, :campaign_id])
    create index(:workflow_states, [:conversation_id])
  end

  def down do
    alter table(:workflow_states) do
      remove :lock_version
      remove :target_intelligence_id
      remove :current_action_attempt_id
      remove :action_generation
      remove :owner_type
      remove :conversation_id
      remove :campaign_id
      remove :linkedin_account_id
    end

    drop table(:linkedin_action_counters)
  end
end
