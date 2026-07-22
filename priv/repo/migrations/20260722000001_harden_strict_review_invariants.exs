defmodule Nerve.Repo.Migrations.HardenStrictReviewInvariants do
  use Ecto.Migration

  def up do
    alter table(:proxy_assignments) do
      add :route_key, :text
    end

    alter table(:messages) do
      add :processing_state, :text, null: false, default: "stored"
      add :processing_result, :text
      add :processing_error, :text
      add :processing_attempts, :integer, null: false, default: 0
      add :processed_at, :utc_datetime_usec
    end

    execute("""
    ALTER TABLE messages
      ADD CONSTRAINT messages_processing_state_check
      CHECK (processing_state IN (
        'stored', 'automation_halted', 'reply_event_recorded',
        'warmth_scored', 'effects_applied', 'completed'
      ))
    """)

    alter table(:drafts) do
      add :evidence_refs, {:array, :uuid}, null: false, default: []
      add :source_urls, {:array, :text}, null: false, default: []
      add :claims, :map, null: false, default: %{}
      add :target_url, :binary
      add :target_intelligence_id, :uuid
      add :content_hash, :text
      add :approved_content_hash, :text
      add :evidence_digest, :text
      add :policy_version, :integer, null: false, default: 1
    end

    alter table(:workflow_states) do
      add :followup_delay_days, :integer
      add :followup_scheduled_at, :utc_datetime_usec
    end

    alter table(:action_attempts) do
      add :local_reconciled_at, :utc_datetime_usec
    end

    create unique_index(:prospects, [:tenant_id, :id],
             name: :prospects_tenant_id_id_index
           )

    create unique_index(:messages, [:tenant_id, :id],
             name: :messages_tenant_id_id_index
           )

    create unique_index(:handoff_cases, [:tenant_id, :id],
             name: :handoff_cases_tenant_id_id_index
           )

    create unique_index(:users, [:tenant_id, :id],
             name: :users_tenant_id_id_index
           )

    execute("""
    ALTER TABLE action_attempts
      ADD CONSTRAINT action_attempts_prospect_tenant_fkey
      FOREIGN KEY (tenant_id, prospect_id)
      REFERENCES prospects (tenant_id, id)
      ON DELETE RESTRICT
    """)

    execute("ALTER TABLE prospect_suppressions DROP CONSTRAINT prospect_suppressions_prospect_id_fkey")

    execute("""
    ALTER TABLE prospect_suppressions
      ADD CONSTRAINT prospect_suppressions_prospect_tenant_fkey
      FOREIGN KEY (tenant_id, prospect_id)
      REFERENCES prospects (tenant_id, id)
      ON DELETE RESTRICT
    """)

    execute("ALTER TABLE prospect_suppressions DROP CONSTRAINT prospect_suppressions_source_message_id_fkey")

    execute("""
    ALTER TABLE prospect_suppressions
      ADD CONSTRAINT prospect_suppressions_message_tenant_fkey
      FOREIGN KEY (tenant_id, source_message_id)
      REFERENCES messages (tenant_id, id)
      ON DELETE RESTRICT
    """)

    create unique_index(:handoff_cases, [:tenant_id, :matched_message_id],
             name: :handoff_cases_one_per_inbound_message
           )

    create table(:handoff_assignment_history, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :handoff_case_id, :uuid, null: false
      add :from_user_id, :uuid
      add :to_user_id, :uuid, null: false
      add :changed_by_user_id, :uuid
      add :reason, :text, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:handoff_assignment_history, [:tenant_id, :handoff_case_id, :inserted_at])

    execute("""
    ALTER TABLE handoff_assignment_history
      ADD CONSTRAINT handoff_assignment_history_case_tenant_fkey
      FOREIGN KEY (tenant_id, handoff_case_id)
      REFERENCES handoff_cases (tenant_id, id)
      ON DELETE CASCADE
    """)

    for {column, name} <- [
          {:from_user_id, :handoff_assignment_history_from_user_tenant_fkey},
          {:to_user_id, :handoff_assignment_history_to_user_tenant_fkey},
          {:changed_by_user_id, :handoff_assignment_history_actor_tenant_fkey}
        ] do
      execute("""
      ALTER TABLE handoff_assignment_history
        ADD CONSTRAINT #{name}
        FOREIGN KEY (tenant_id, #{column})
        REFERENCES users (tenant_id, id)
        ON DELETE RESTRICT
      """)
    end

    execute("ALTER TABLE handoff_assignment_history ENABLE ROW LEVEL SECURITY")
    execute("ALTER TABLE handoff_assignment_history FORCE ROW LEVEL SECURITY")

    execute("""
    CREATE POLICY tenant_isolation ON handoff_assignment_history
      FOR ALL
      USING      (tenant_id = current_setting('app.current_tenant', true)::uuid)
      WITH CHECK (tenant_id = current_setting('app.current_tenant', true)::uuid)
    """)

    execute("GRANT SELECT, INSERT, UPDATE, DELETE ON handoff_assignment_history TO nerve_app")

    # Any assignment created before account-specific route keys existed is not
    # safe to execute. Quarantine it and fence the account; reprovisioning creates
    # the deterministic provider route and requires a fresh egress verification.
    execute("""
    UPDATE proxy_assignments
    SET status = 'failed', updated_at = now()
    WHERE route_key IS NULL
    """)

    execute("""
    UPDATE linkedin_accounts AS account
    SET status = 'paused',
        health_status = 'unknown',
        pause_reason = 'proxy_route_reprovision_required',
        paused_at = now(),
        connection_version = connection_version + 1,
        updated_at = now()
    WHERE EXISTS (
      SELECT 1 FROM proxy_assignments AS assignment
      WHERE assignment.linkedin_account_id = account.id
        AND assignment.route_key IS NULL
    )
      AND account.pause_reason IS DISTINCT FROM 'proxy_route_reprovision_required'
    """)

    execute("""
    INSERT INTO proxy_assignment_history (
      id, tenant_id, linkedin_account_id, provider_ref, credential_version,
      status, inserted_at
    )
    SELECT gen_random_uuid(), tenant_id, linkedin_account_id,
           COALESCE(provider_ref, 'legacy_import'), credential_version,
           'quarantined', now()
    FROM proxy_assignments
    WHERE route_key IS NULL
    """)

    execute("""
    INSERT INTO notification_deliveries (
      id, tenant_id, recipient_user_id, channel, status, attempts, kind,
      payload, idempotency_key, inserted_at, updated_at
    )
    SELECT gen_random_uuid(), account.tenant_id, users.id, 'in_app', 'pending', 0,
           'proxy_route_reprovision_required',
           jsonb_build_object('linkedin_account_id', account.id::text),
           'proxy-migration:' || account.id::text || ':' || users.id::text,
           now(), now()
    FROM linkedin_accounts AS account
    JOIN users ON users.tenant_id = account.tenant_id
    WHERE account.pause_reason IN (
      'proxy_migration_reverification_required',
      'proxy_route_reprovision_required'
    )
    ON CONFLICT DO NOTHING
    """)
  end

  def down do
    raise "irreversible safety migration: tenant constraints and proxy quarantine must be preserved"
  end
end
