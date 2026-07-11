defmodule Nerve.Repo.Migrations.CreateMVPPlatformFoundations do
  use Ecto.Migration

  @tables [:linkedin_accounts, :campaigns, :action_attempts]

  def up do
    create table(:linkedin_accounts, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :name, :text, null: false
      add :profile_url, :binary
      add :session_state, :binary
      add :proxy_url, :binary
      add :timezone, :text, null: false, default: "Etc/UTC"
      add :status, :text, null: false, default: "paused"
      add :health_status, :text, null: false, default: "unknown"
      add :warmup_started_on, :date
      add :pause_reason, :text
      add :paused_at, :utc_datetime_usec
      add :last_health_checked_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:linkedin_accounts, [:tenant_id])
    create unique_index(:linkedin_accounts, [:tenant_id, :id])
    create index(:linkedin_accounts, [:tenant_id, :status])

    # Composite keys prevent a row from linking to an object owned by another tenant.
    create unique_index(:icps, [:tenant_id, :id])

    create table(:campaigns, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :linkedin_account_id, :uuid, null: false
      add :icp_id, :uuid
      add :name, :text, null: false
      add :offer, :text, null: false
      add :voice, :text, null: false
      add :cta, :text, null: false
      add :automation_policy, :text, null: false, default: "automatic"
      add :status, :text, null: false, default: "draft"
      add :max_followups, :integer, null: false, default: 2
      add :followup_interval_days, :integer, null: false, default: 3
      timestamps(type: :utc_datetime_usec)
    end

    create index(:campaigns, [:tenant_id])
    create unique_index(:campaigns, [:tenant_id, :id])
    create index(:campaigns, [:tenant_id, :status])
    create index(:campaigns, [:tenant_id, :linkedin_account_id])

    execute """
    ALTER TABLE campaigns
      ADD CONSTRAINT campaigns_linkedin_account_tenant_fkey
      FOREIGN KEY (tenant_id, linkedin_account_id)
      REFERENCES linkedin_accounts (tenant_id, id)
      ON DELETE RESTRICT
    """

    execute """
    ALTER TABLE campaigns
      ADD CONSTRAINT campaigns_icp_tenant_fkey
      FOREIGN KEY (tenant_id, icp_id)
      REFERENCES icps (tenant_id, id)
      ON DELETE RESTRICT
    """

    create table(:action_attempts, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :linkedin_account_id, :uuid, null: false
      add :campaign_id, :uuid
      add :action_type, :text, null: false
      add :idempotency_key, :text, null: false
      add :outcome, :text, null: false, default: "pending"
      add :request_params, :map, null: false, default: %{}
      add :external_evidence, :map, null: false, default: %{}
      add :error_reason, :text
      add :dispatched_at, :utc_datetime_usec
      add :resolved_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:action_attempts, [:tenant_id])
    create index(:action_attempts, [:tenant_id, :linkedin_account_id])
    create index(:action_attempts, [:tenant_id, :campaign_id])
    create index(:action_attempts, [:tenant_id, :outcome])
    create unique_index(:action_attempts, [:linkedin_account_id, :idempotency_key])

    execute """
    ALTER TABLE action_attempts
      ADD CONSTRAINT action_attempts_linkedin_account_tenant_fkey
      FOREIGN KEY (tenant_id, linkedin_account_id)
      REFERENCES linkedin_accounts (tenant_id, id)
      ON DELETE RESTRICT
    """

    execute """
    ALTER TABLE action_attempts
      ADD CONSTRAINT action_attempts_campaign_tenant_fkey
      FOREIGN KEY (tenant_id, campaign_id)
      REFERENCES campaigns (tenant_id, id)
      ON DELETE RESTRICT
    """

    Enum.each(@tables, &enable_tenant_rls/1)
  end

  def down do
    drop table(:action_attempts)
    drop table(:campaigns)
    drop table(:linkedin_accounts)
    drop_if_exists unique_index(:icps, [:tenant_id, :id])
  end

  defp enable_tenant_rls(table) do
    execute "ALTER TABLE #{table} ENABLE ROW LEVEL SECURITY"
    execute "ALTER TABLE #{table} FORCE ROW LEVEL SECURITY"

    execute """
    CREATE POLICY tenant_isolation ON #{table}
      FOR ALL
      USING      (tenant_id = current_setting('app.current_tenant', true)::uuid)
      WITH CHECK (tenant_id = current_setting('app.current_tenant', true)::uuid)
    """

    execute "GRANT SELECT, INSERT, UPDATE, DELETE ON #{table} TO nerve_app"
  end
end
