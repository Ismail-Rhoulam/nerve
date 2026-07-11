defmodule Nerve.Repo.Migrations.CreateWorkflowStates do
  use Ecto.Migration

  # Durable state for the OTP prospect-workflow engine (.docs/02). One row per active
  # prospect: the GenServer rehydrates from here on boot/crash, so week-long workflows
  # survive restarts. `paused` is a STATE (a human-in-the-loop gate), not a blocked
  # receive. Plane A, forced RLS.
  def up do
    create table(:workflow_states, primary_key: false) do
      add :prospect_id, references(:prospects, type: :uuid, on_delete: :delete_all), primary_key: true
      add :tenant_id, :uuid, null: false
      add :stage, :text, null: false, default: "follow"
      add :next_action_at, :utc_datetime_usec
      add :paused, :boolean, null: false, default: false
      add :paused_reason, :text
      add :pending_draft_id, :uuid
      add :attempts, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end

    create index(:workflow_states, [:tenant_id])
    create index(:workflow_states, [:tenant_id, :stage])

    execute "ALTER TABLE workflow_states ENABLE ROW LEVEL SECURITY",
            "ALTER TABLE workflow_states DISABLE ROW LEVEL SECURITY"

    execute "ALTER TABLE workflow_states FORCE ROW LEVEL SECURITY",
            "ALTER TABLE workflow_states NO FORCE ROW LEVEL SECURITY"

    execute """
            CREATE POLICY tenant_isolation ON workflow_states
              FOR ALL
              USING      (tenant_id = current_setting('app.current_tenant', true)::uuid)
              WITH CHECK (tenant_id = current_setting('app.current_tenant', true)::uuid)
            """,
            "DROP POLICY tenant_isolation ON workflow_states"

    execute "GRANT SELECT, INSERT, UPDATE, DELETE ON workflow_states TO nerve_app",
            "REVOKE ALL ON workflow_states FROM nerve_app"
  end

  def down, do: drop(table(:workflow_states))
end
