defmodule Nerve.Repo.Migrations.CreateBrowserActionAttempts do
  use Ecto.Migration

  @statuses ~w(pending done failed_safe outcome_unknown)

  def up do
    create table(:browser_action_attempts, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :prospect_id, references(:prospects, type: :uuid, on_delete: :delete_all), null: false
      add :action, :text, null: false
      add :status, :text, null: false, default: "pending"
      add :request_params, :map, null: false, default: %{}
      add :response, :map, null: false, default: %{}
      add :error, :text

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:browser_action_attempts, :browser_action_attempts_status_in_catalog,
             check: "status IN (#{Enum.map_join(@statuses, ",", &"'#{&1}'")})"
           )

    create index(:browser_action_attempts, [:tenant_id, :prospect_id])
    create index(:browser_action_attempts, [:tenant_id, :status])

    execute "ALTER TABLE browser_action_attempts ENABLE ROW LEVEL SECURITY",
            "ALTER TABLE browser_action_attempts DISABLE ROW LEVEL SECURITY"

    execute "ALTER TABLE browser_action_attempts FORCE ROW LEVEL SECURITY",
            "ALTER TABLE browser_action_attempts NO FORCE ROW LEVEL SECURITY"

    execute """
            CREATE POLICY tenant_isolation ON browser_action_attempts
              FOR ALL
              USING      (tenant_id = current_setting('app.current_tenant')::uuid)
              WITH CHECK (tenant_id = current_setting('app.current_tenant')::uuid)
            """,
            "DROP POLICY tenant_isolation ON browser_action_attempts"

    execute "GRANT SELECT, INSERT, UPDATE, DELETE ON browser_action_attempts TO nerve_app",
            "REVOKE ALL ON browser_action_attempts FROM nerve_app"
  end

  def down do
    drop table(:browser_action_attempts)
  end
end
