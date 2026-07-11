defmodule Nerve.Repo.Migrations.CreateLinkedInAccountsAndScopeSafety do
  use Ecto.Migration

  @account_statuses ~w(active paused reauth_required suspended)
  @health_statuses ~w(ok expired challenged unknown)

  def up do
    create table(:linkedin_accounts, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :user_id, references(:users, type: :uuid, on_delete: :nilify_all)
      add :label, :text, null: false
      add :session_key, :text, null: false
      add :status, :text, null: false, default: "active"
      add :health_status, :text, null: false, default: "unknown"
      add :pause_reason, :text
      add :timezone, :text
      add :warmup_started_on, :date
      add :is_default, :boolean, null: false, default: false
      add :last_health_at, :utc_datetime_usec
      add :last_reauth_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:linkedin_accounts, :linkedin_accounts_status_in_catalog,
             check: "status IN (#{Enum.map_join(@account_statuses, ",", &"'#{&1}'")})"
           )

    create constraint(:linkedin_accounts, :linkedin_accounts_health_status_in_catalog,
             check: "health_status IN (#{Enum.map_join(@health_statuses, ",", &"'#{&1}'")})"
           )

    create index(:linkedin_accounts, [:tenant_id])
    create index(:linkedin_accounts, [:tenant_id, :status])
    create unique_index(:linkedin_accounts, [:tenant_id, :session_key])

    create unique_index(:linkedin_accounts, [:tenant_id],
             where: "is_default = true",
             name: :linkedin_accounts_one_default_per_tenant_index
           )

    execute """
    INSERT INTO linkedin_accounts (
      id, tenant_id, label, session_key, status, health_status, timezone,
      warmup_started_on, is_default, inserted_at, updated_at
    )
    SELECT
      gen_random_uuid(), id, 'Default LinkedIn account', 'default-' || id::text,
      'active', 'unknown', timezone, warmup_started_on, true, NOW(), NOW()
    FROM tenants
    """

    scope_proxy_assignments()
    scope_action_counters()
    scope_action_attempts()

    enable_linkedin_accounts_rls()
  end

  def down do
    unscope_action_attempts()
    unscope_action_counters()
    unscope_proxy_assignments()
    drop table(:linkedin_accounts)
  end

  defp enable_linkedin_accounts_rls do
    execute "ALTER TABLE linkedin_accounts ENABLE ROW LEVEL SECURITY",
            "ALTER TABLE linkedin_accounts DISABLE ROW LEVEL SECURITY"

    execute "ALTER TABLE linkedin_accounts FORCE ROW LEVEL SECURITY",
            "ALTER TABLE linkedin_accounts NO FORCE ROW LEVEL SECURITY"

    execute """
            CREATE POLICY tenant_isolation ON linkedin_accounts
              FOR ALL
              USING      (tenant_id = current_setting('app.current_tenant')::uuid)
              WITH CHECK (tenant_id = current_setting('app.current_tenant')::uuid)
            """,
            "DROP POLICY tenant_isolation ON linkedin_accounts"

    execute "GRANT SELECT, INSERT, UPDATE, DELETE ON linkedin_accounts TO nerve_app",
            "REVOKE ALL ON linkedin_accounts FROM nerve_app"
  end

  defp scope_proxy_assignments do
    execute "ALTER TABLE proxy_assignments NO FORCE ROW LEVEL SECURITY"
    execute "ALTER TABLE proxy_assignments DISABLE ROW LEVEL SECURITY"

    alter table(:proxy_assignments) do
      add :linkedin_account_id,
          references(:linkedin_accounts, type: :uuid, on_delete: :delete_all)
    end

    execute """
    UPDATE proxy_assignments pa
    SET linkedin_account_id = la.id
    FROM linkedin_accounts la
    WHERE la.tenant_id = pa.tenant_id AND la.is_default = true
    """

    alter table(:proxy_assignments) do
      modify :linkedin_account_id, :uuid, null: false
    end

    execute "ALTER TABLE proxy_assignments DROP CONSTRAINT proxy_assignments_pkey"
    execute "ALTER TABLE proxy_assignments ADD PRIMARY KEY (linkedin_account_id)"
    create index(:proxy_assignments, [:tenant_id])

    execute "ALTER TABLE proxy_assignments ENABLE ROW LEVEL SECURITY"
    execute "ALTER TABLE proxy_assignments FORCE ROW LEVEL SECURITY"
  end

  defp unscope_proxy_assignments do
    drop_if_exists index(:proxy_assignments, [:tenant_id])
    execute "ALTER TABLE proxy_assignments DROP CONSTRAINT IF EXISTS proxy_assignments_pkey"
    execute "ALTER TABLE proxy_assignments ADD PRIMARY KEY (tenant_id)"

    alter table(:proxy_assignments) do
      remove :linkedin_account_id
    end
  end

  defp scope_action_counters do
    execute "ALTER TABLE action_counters NO FORCE ROW LEVEL SECURITY"
    execute "ALTER TABLE action_counters DISABLE ROW LEVEL SECURITY"

    alter table(:action_counters) do
      add :linkedin_account_id,
          references(:linkedin_accounts, type: :uuid, on_delete: :delete_all)
    end

    execute """
    UPDATE action_counters ac
    SET linkedin_account_id = la.id
    FROM linkedin_accounts la
    WHERE la.tenant_id = ac.tenant_id AND la.is_default = true
    """

    alter table(:action_counters) do
      modify :linkedin_account_id, :uuid, null: false
    end

    execute "ALTER TABLE action_counters DROP CONSTRAINT action_counters_pkey"
    execute "ALTER TABLE action_counters ADD PRIMARY KEY (linkedin_account_id)"
    create index(:action_counters, [:tenant_id])

    execute "ALTER TABLE action_counters ENABLE ROW LEVEL SECURITY"
    execute "ALTER TABLE action_counters FORCE ROW LEVEL SECURITY"
  end

  defp unscope_action_counters do
    drop_if_exists index(:action_counters, [:tenant_id])
    execute "ALTER TABLE action_counters DROP CONSTRAINT IF EXISTS action_counters_pkey"
    execute "ALTER TABLE action_counters ADD PRIMARY KEY (tenant_id)"

    alter table(:action_counters) do
      remove :linkedin_account_id
    end
  end

  defp scope_action_attempts do
    execute "ALTER TABLE browser_action_attempts NO FORCE ROW LEVEL SECURITY"
    execute "ALTER TABLE browser_action_attempts DISABLE ROW LEVEL SECURITY"

    alter table(:browser_action_attempts) do
      add :linkedin_account_id,
          references(:linkedin_accounts, type: :uuid, on_delete: :nilify_all)
    end

    execute """
    UPDATE browser_action_attempts baa
    SET linkedin_account_id = la.id
    FROM linkedin_accounts la
    WHERE la.tenant_id = baa.tenant_id AND la.is_default = true
    """

    create index(:browser_action_attempts, [:tenant_id, :linkedin_account_id])

    execute "ALTER TABLE browser_action_attempts ENABLE ROW LEVEL SECURITY"
    execute "ALTER TABLE browser_action_attempts FORCE ROW LEVEL SECURITY"
  end

  defp unscope_action_attempts do
    drop_if_exists index(:browser_action_attempts, [:tenant_id, :linkedin_account_id])

    alter table(:browser_action_attempts) do
      remove :linkedin_account_id
    end
  end
end
