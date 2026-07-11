defmodule Nerve.Repo.Migrations.CreateHandoffCasesAndNotifications do
  use Ecto.Migration

  @case_statuses ~w(open acknowledged resolved frozen)
  @notification_statuses ~w(unread read)

  def up do
    create table(:handoff_cases, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :prospect_id, references(:prospects, type: :uuid, on_delete: :delete_all), null: false
      add :draft_id, references(:drafts, type: :uuid, on_delete: :nilify_all)
      add :owner_id, references(:users, type: :uuid, on_delete: :nilify_all)
      add :assignee_id, references(:users, type: :uuid, on_delete: :nilify_all)
      add :status, :text, null: false, default: "open"
      add :signal, :text, null: false
      add :classification, :text, null: false
      add :reply_body, :binary
      add :opened_at, :utc_datetime_usec, null: false
      add :acknowledged_at, :utc_datetime_usec
      add :resolved_at, :utc_datetime_usec
      add :resolution, :text

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:handoff_cases, :handoff_cases_status_in_catalog,
             check: "status IN (#{Enum.map_join(@case_statuses, ",", &"'#{&1}'")})"
           )

    create index(:handoff_cases, [:tenant_id, :status])
    create index(:handoff_cases, [:tenant_id, :prospect_id])

    create table(:notifications, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :user_id, references(:users, type: :uuid, on_delete: :delete_all), null: false
      add :handoff_case_id, references(:handoff_cases, type: :uuid, on_delete: :delete_all)
      add :kind, :text, null: false
      add :status, :text, null: false, default: "unread"
      add :payload, :map, null: false, default: %{}
      add :read_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:notifications, :notifications_status_in_catalog,
             check: "status IN (#{Enum.map_join(@notification_statuses, ",", &"'#{&1}'")})"
           )

    create index(:notifications, [:tenant_id, :user_id, :status])

    for table <- ["handoff_cases", "notifications"] do
      execute "ALTER TABLE #{table} ENABLE ROW LEVEL SECURITY",
              "ALTER TABLE #{table} DISABLE ROW LEVEL SECURITY"

      execute "ALTER TABLE #{table} FORCE ROW LEVEL SECURITY",
              "ALTER TABLE #{table} NO FORCE ROW LEVEL SECURITY"

      execute """
              CREATE POLICY tenant_isolation ON #{table}
                FOR ALL
                USING      (tenant_id = current_setting('app.current_tenant')::uuid)
                WITH CHECK (tenant_id = current_setting('app.current_tenant')::uuid)
              """,
              "DROP POLICY tenant_isolation ON #{table}"

      execute "GRANT SELECT, INSERT, UPDATE, DELETE ON #{table} TO nerve_app",
              "REVOKE ALL ON #{table} FROM nerve_app"
    end
  end

  def down do
    drop table(:notifications)
    drop table(:handoff_cases)
  end
end
