defmodule Nerve.Repo.Migrations.AddConsentAndHandoffLifecycle do
  use Ecto.Migration

  def up do
    create table(:prospect_suppressions, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :prospect_id, references(:prospects, type: :uuid, on_delete: :restrict), null: false
      add :scope, :text, null: false, default: "all_automation"
      add :reason, :text, null: false
      add :source_message_id, references(:messages, type: :uuid, on_delete: :restrict)
      add :matched_phrase, :binary
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:prospect_suppressions, [:tenant_id, :prospect_id, :scope])
    create index(:prospect_suppressions, [:tenant_id, :reason])

    execute("""
    CREATE OR REPLACE FUNCTION suppressions_reject_mutation() RETURNS trigger AS $$
    BEGIN
      RAISE EXCEPTION 'prospect suppressions are permanent: % rejected', TG_OP;
    END;
    $$ LANGUAGE plpgsql;
    """)

    execute("""
    CREATE TRIGGER prospect_suppressions_no_update_delete
      BEFORE UPDATE OR DELETE ON prospect_suppressions
      FOR EACH ROW EXECUTE FUNCTION suppressions_reject_mutation();
    """)

    execute("ALTER TABLE prospect_suppressions ENABLE ROW LEVEL SECURITY")
    execute("ALTER TABLE prospect_suppressions FORCE ROW LEVEL SECURITY")

    execute("""
    CREATE POLICY tenant_isolation ON prospect_suppressions
      FOR ALL
      USING      (tenant_id = current_setting('app.current_tenant', true)::uuid)
      WITH CHECK (tenant_id = current_setting('app.current_tenant', true)::uuid)
    """)

    execute("GRANT SELECT, INSERT, UPDATE, DELETE ON prospect_suppressions TO nerve_app")

    alter table(:workflow_states) do
      add :followup_count, :integer, null: false, default: 0
      add :pending_kind, :text
    end

    alter table(:handoff_signals) do
      add :signal_key, :uuid, null: false, default: fragment("gen_random_uuid()")
      add :supersedes_id, references(:handoff_signals, type: :uuid, on_delete: :nilify_all)
    end

    create unique_index(:handoff_signals, [:tenant_id, :signal_key, :version])

    execute("ALTER TABLE notification_deliveries ALTER COLUMN handoff_case_id DROP NOT NULL")

    alter table(:notification_deliveries) do
      add :kind, :text, null: false, default: "handoff"
      add :payload, :map, null: false, default: %{}
      add :idempotency_key, :text
      add :escalated_at, :utc_datetime_usec
    end

    create unique_index(:notification_deliveries, [:tenant_id, :idempotency_key, :channel],
             where: "idempotency_key IS NOT NULL",
             name: :notification_deliveries_idempotency
           )
  end

  def down do
    drop index(:notification_deliveries, [:tenant_id, :idempotency_key, :channel],
           name: :notification_deliveries_idempotency
         )

    alter table(:notification_deliveries) do
      remove :escalated_at
      remove :idempotency_key
      remove :payload
      remove :kind
    end

    drop index(:handoff_signals, [:tenant_id, :signal_key, :version])

    alter table(:handoff_signals) do
      remove :supersedes_id
      remove :signal_key
    end

    alter table(:workflow_states) do
      remove :pending_kind
      remove :followup_count
    end

    execute(
      "DROP TRIGGER IF EXISTS prospect_suppressions_no_update_delete ON prospect_suppressions"
    )

    drop table(:prospect_suppressions)
    execute("DROP FUNCTION IF EXISTS suppressions_reject_mutation()")
  end
end
