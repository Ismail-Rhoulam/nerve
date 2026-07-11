defmodule Nerve.Repo.Migrations.BaselineSchema do
  use Ecto.Migration

  # Consolidated baseline schema — a pre-production squash of the original 14 migrations
  # into a single fresh-start file. It builds the full Nerve schema in one step:
  #
  #   * the two-plane data model (.docs/03): Plane A (identity/PII) vs Plane B (learning);
  #   * FORCE Row-Level Security + a fail-closed tenant_isolation policy on every
  #     tenant-scoped Plane A table;
  #   * the append-only Plane B `events` TimescaleDB hypertable;
  #   * Oban's durable job tables (durable scheduling on Postgres, no external broker);
  #   * the MVP lifecycle domains: LinkedIn accounts, campaigns, action attempts,
  #     conversations, messages, configurable handoffs, and notifications.
  #
  # Squashing is safe here only because there is no deployed database to migrate: the
  # final schema this produces is identical to replaying the 14 originals in order.

  # Every table carrying :tenant_id is isolated by FORCE RLS + the tenant_isolation policy.
  @tenant_tables ~w(prospects icps linkedin_accounts users users_tokens campaigns action_attempts drafts action_counters proxy_assignments workflow_states prospect_intelligence conversations messages handoff_signals handoff_cases notification_deliveries linkedin_action_counters)

  def up do
    # ---- Global registry (NOT tenant-isolated: routing resolves before tenant context) ----
    create table(:tenants, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :name, :text, null: false
      add :slug, :text, null: false
      add :timezone, :text, null: false, default: "Etc/UTC"
      add :data_sharing_tier, :text, null: false, default: "anonymized_benchmarks"
      add :status, :text, null: false, default: "active"
      add :warmup_started_on, :date
      add :cell_id, :text, null: false, default: "cell_0"
      add :db_dsn, :text
      add :tenant_secret, :binary, null: false
      add :retention_months, :integer, null: false, default: 24

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:tenants, [:slug])
    create index(:tenants, [:cell_id])

    # ---- Plane B — the Learning Plane: PII-free, cross-tenant, append-only (.docs/03) ----
    create table(:message_variants, primary_key: false) do
      add :variant_id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      # Template with {placeholders}; NEVER a rendered message (no PII).
      add :body_template, :text, null: false
      add :structural_features, :map, null: false, default: %{}
      add :generated_by, :text, null: false, default: "human"
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create table(:events, primary_key: false) do
      add :event_id, :uuid, null: false, default: fragment("gen_random_uuid()")
      add :occurred_at, :utc_datetime_usec, null: false
      add :tenant_ref, :text, null: false
      add :prospect_ref, :text
      add :event_type, :text, null: false
      add :campaign_ref, :text

      add :variant_id,
          references(:message_variants, column: :variant_id, type: :uuid, on_delete: :nilify_all)

      add :payload, :map, null: false, default: %{}
      # Score AT TIME of event — a snapshot, critical for training/audit (.docs/03).
      add :fit_score, :integer
      add :warmth_score, :integer
    end

    # Composite PK required by the hypertable (the partition key must be included).
    execute "ALTER TABLE events ADD PRIMARY KEY (event_id, occurred_at)"

    execute(
      "SELECT create_hypertable('events', 'occurred_at', chunk_time_interval => INTERVAL '7 days')",
      "SELECT 1"
    )

    # Closed event catalog (v0). Defense in depth: the Elixir enum, the Python gate
    # ALLOW_LIST, and this CHECK constraint all agree (.docs/03).
    execute """
    ALTER TABLE events ADD CONSTRAINT events_event_type_in_catalog CHECK (event_type IN (
      'suspect_imported','prospect_discovered','fit_scored','fit_qualified','fit_disqualified',
      'warming_started','followed','post_liked','comment_drafted','comment_approved',
      'comment_posted','comment_received_reply','comment_reply_received','connection_sent',
      'connection_accepted','profile_view_received','content_reaction_received','warmth_scored',
      'warmth_threshold_crossed','message_generated','message_sent','followup_sent','message_replied',
      'reply_classified','handoff_signal_detected','handoff_created','handoff_acknowledged',
      'handoff_resolved','automation_paused','automation_resumed','opt_out','sql_handoff',
      'meeting_booked','deal_won','deal_lost','account_warning','account_restricted'
    ))
    """

    create index(:events, [:tenant_ref, "occurred_at DESC"])
    create index(:events, [:prospect_ref, "occurred_at DESC"])
    create index(:events, [:event_type])

    # Append-only is enforced IN THE DATABASE, two layers:
    # 1) the app role loses UPDATE/DELETE/TRUNCATE entirely;
    execute "REVOKE UPDATE, DELETE, TRUNCATE ON events FROM nerve_app"

    # 2) a trigger rejects UPDATE/DELETE even for the owner (defense in depth).
    execute """
    CREATE OR REPLACE FUNCTION events_reject_mutation() RETURNS trigger AS $$
    BEGIN
      RAISE EXCEPTION 'events is append-only (Plane B, .docs/03): % rejected', TG_OP;
    END;
    $$ LANGUAGE plpgsql;
    """

    execute """
    CREATE TRIGGER events_no_update_delete
      BEFORE UPDATE OR DELETE ON events
      FOR EACH ROW EXECUTE FUNCTION events_reject_mutation();
    """

    # ---- Durable job queue on Postgres (no external broker, .docs/01) ----
    Oban.Migration.up(version: 14)

    # ---- Plane A — Identity Plane: PII, encrypted at rest, forced RLS per tenant ----

    # The ICP a tenant defines at onboarding — the input to discovery + Fit scoring.
    # Versioned: an immutable (profile_id, version) with exactly one active version.
    create table(:icps, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :name, :text, null: false
      add :status, :text, null: false, default: "active"
      add :targeting, :map, null: false, default: %{}
      add :signals, :map, null: false, default: %{}
      add :daily_source_cap, :integer, null: false, default: 25
      add :sourcing_session_id, :text
      add :last_sourced_at, :utc_datetime_usec
      add :profile_id, :uuid, null: false
      add :version, :integer, null: false, default: 1
      add :active, :boolean, null: false, default: true
      add :fit_weights, :map, null: false, default: %{}
      add :fit_threshold, :integer, null: false, default: 70
      add :exclusions, :map, null: false, default: %{}
      timestamps(type: :utc_datetime_usec)
    end

    create index(:icps, [:tenant_id])
    create index(:icps, [:tenant_id, :status])
    # Composite unique key lets tenant-scoped FKs prevent cross-tenant references.
    create unique_index(:icps, [:tenant_id, :id])
    create unique_index(:icps, [:tenant_id, :profile_id, :version])

    create unique_index(:icps, [:tenant_id, :profile_id],
             where: "active = true",
             name: :icps_one_active_version
           )

    # A connected LinkedIn account: the per-account session/proxy/warm-up/health boundary
    # (safety state is scoped here, not to the tenant, so one tenant can run several).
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

    # Operator accounts (workspace-scoped auth) + login tokens.
    create table(:users, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :email, :text, null: false
      add :hashed_password, :text, null: false
      add :role, :text, null: false, default: "operator"
      add :confirmed_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:users, [:tenant_id, :email])

    create table(:users_tokens, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :user_id, references(:users, type: :uuid, on_delete: :delete_all), null: false
      add :token, :binary, null: false
      add :context, :text, null: false
      add :sent_to, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:users_tokens, [:user_id])
    create unique_index(:users_tokens, [:context, :token])

    # Prospects: the core PII identity rows (encrypted at rest), scored against a
    # specific immutable ICP version.
    create table(:prospects, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false

      # PII / PII-adjacent — encrypted at rest via Cloak (stored as bytea).
      add :full_name, :binary
      add :linkedin_url, :binary, null: false
      add :email, :binary
      add :company_name, :binary
      add :title, :binary

      add :external_crm_ref, :text

      # The ONLY identifier that crosses into Plane B — HMAC-SHA256(tenant_secret, url).
      add :prospect_ref, :text, null: false

      add :fit_features, :map, null: false, default: %{}

      add :fit_score, :integer
      add :fit_band, :text
      add :warmth_score, :integer, null: false, default: 0
      add :status, :text, null: false, default: "suspect"
      add :connected, :boolean, null: false, default: false
      add :connection_sent_at, :utc_datetime_usec
      add :last_event_at, :utc_datetime_usec
      add :imported_at, :utc_datetime_usec

      # The immutable ICP version this prospect's Fit score was computed against.
      add :fit_icp_id, references(:icps, type: :uuid, on_delete: :nilify_all)
      add :fit_icp_version, :integer
      add :fit_threshold, :integer

      timestamps(type: :utc_datetime_usec)
    end

    create index(:prospects, [:tenant_id])
    create unique_index(:prospects, [:prospect_ref])
    create index(:prospects, [:tenant_id, :status])
    create index(:prospects, [:tenant_id, :fit_score])
    create index(:prospects, [:tenant_id, :fit_icp_id])

    # Campaigns: account binding + message policy + lifecycle. Tenant-scoped composite
    # FKs stop a campaign from ever referencing another tenant's account or ICP.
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

    # Durable idempotency ledger for external LinkedIn mutations (never blind-retry).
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

    # Outreach drafts (a rendered body can carry PII → identity plane). A draft is
    # posted/sent ONLY via a human approval action (Nerve.Outreach state machine).
    create table(:drafts, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :prospect_id, references(:prospects, type: :uuid, on_delete: :delete_all), null: false

      add :kind, :text, null: false
      add :status, :text, null: false, default: "pending"
      add :body, :text, null: false
      add :context_ref, :text
      add :variant_id, :uuid
      add :generated_by, :text, null: false, default: "stub"

      add :approved_by, :uuid
      add :approved_at, :utc_datetime_usec
      add :dispatched_at, :utc_datetime_usec

      add :reply_body, :text
      add :reply_classification, :text

      timestamps(type: :utc_datetime_usec)
    end

    create index(:drafts, [:tenant_id])
    create index(:drafts, [:tenant_id, :status])
    create index(:drafts, [:prospect_id])

    # Legacy per-tenant action counters (kept alongside the per-account counters below).
    create table(:action_counters, primary_key: false) do
      add :tenant_id, :uuid, primary_key: true, null: false
      add :day, :date
      add :daily_count, :integer, null: false, default: 0
      add :week_start, :date
      add :weekly_conn_count, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end

    # Per-tenant proxy assignment (endpoint carries credentials → encrypted).
    create table(:proxy_assignments, primary_key: false) do
      add :tenant_id, :uuid, primary_key: true, null: false
      add :proxy_url, :binary, null: false
      add :provider_ref, :text
      add :status, :text, null: false, default: "active"
      add :request_count, :integer, null: false, default: 0
      add :last_used_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    # Durable OTP workflow state, scoped to a LinkedIn account + campaign + conversation.
    create table(:workflow_states, primary_key: false) do
      add :prospect_id, references(:prospects, type: :uuid, on_delete: :delete_all),
        primary_key: true

      add :tenant_id, :uuid, null: false
      add :stage, :text, null: false, default: "follow"
      add :next_action_at, :utc_datetime_usec
      add :paused, :boolean, null: false, default: false
      add :paused_reason, :text
      add :pending_draft_id, :uuid
      add :attempts, :integer, null: false, default: 0
      add :linkedin_account_id, :uuid
      add :campaign_id, :uuid
      add :conversation_id, :uuid
      add :owner_type, :text, null: false, default: "automation"
      add :action_generation, :integer, null: false, default: 0
      add :current_action_attempt_id, :uuid
      add :target_intelligence_id, :uuid
      add :lock_version, :integer, null: false, default: 1
      timestamps(type: :utc_datetime_usec)
    end

    create index(:workflow_states, [:tenant_id])
    create index(:workflow_states, [:tenant_id, :stage])
    create index(:workflow_states, [:tenant_id, :linkedin_account_id])
    create index(:workflow_states, [:tenant_id, :campaign_id])
    create index(:workflow_states, [:conversation_id])

    # Provenance-backed prospect intelligence dossier (facts + source evidence).
    create table(:prospect_intelligence, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :prospect_id, references(:prospects, type: :uuid, on_delete: :delete_all), null: false
      add :fact_type, :text, null: false
      add :fact_data, :map, null: false, default: %{}
      add :source_type, :text, null: false
      add :source_url, :binary
      add :captured_at, :utc_datetime_usec, null: false
      add :fresh_until, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:prospect_intelligence, [:tenant_id, :prospect_id])
    create index(:prospect_intelligence, [:tenant_id, :prospect_id, :fact_type])

    # Conversations + message history (bodies are PII → identity plane).
    create table(:conversations, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :prospect_id, references(:prospects, type: :uuid, on_delete: :delete_all), null: false
      add :campaign_id, references(:campaigns, type: :uuid, on_delete: :nilify_all)

      add :linkedin_account_id,
          references(:linkedin_accounts, type: :uuid, on_delete: :nilify_all)

      add :owner_type, :text, null: false, default: "automation"
      add :owner_user_id, references(:users, type: :uuid, on_delete: :nilify_all)
      add :status, :text, null: false, default: "active"
      add :last_inbound_at, :utc_datetime_usec
      add :last_outbound_at, :utc_datetime_usec
      add :lock_version, :integer, null: false, default: 1
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:conversations, [:tenant_id, :prospect_id, :campaign_id])
    create index(:conversations, [:tenant_id, :status])

    create table(:messages, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false

      add :conversation_id,
          references(:conversations, type: :uuid, on_delete: :delete_all),
          null: false

      add :direction, :text, null: false
      add :body, :binary, null: false
      add :external_ref, :text
      add :dedup_key, :text, null: false
      add :status, :text, null: false, default: "received"
      add :occurred_at, :utc_datetime_usec, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:messages, [:tenant_id, :dedup_key])
    create index(:messages, [:conversation_id, :occurred_at])

    # Tenant-configured handoff signals + the cases + notifications they raise.
    create table(:handoff_signals, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :name, :text, null: false
      add :description, :text, null: false
      add :examples, {:array, :text}, null: false, default: []
      add :conditions, :map, null: false, default: %{}
      add :confidence_threshold, :float, null: false, default: 0.8
      add :severity, :text, null: false, default: "normal"
      add :assignee_user_id, references(:users, type: :uuid, on_delete: :nilify_all)
      add :notification_policy, :map, null: false, default: %{"in_app" => true, "email" => true}
      add :active, :boolean, null: false, default: true
      add :version, :integer, null: false, default: 1
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:handoff_signals, [:tenant_id, :name, :version])
    create index(:handoff_signals, [:tenant_id, :active])

    create table(:handoff_cases, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false

      add :conversation_id,
          references(:conversations, type: :uuid, on_delete: :delete_all),
          null: false

      add :handoff_signal_id,
          references(:handoff_signals, type: :uuid, on_delete: :restrict),
          null: false

      add :signal_version, :integer, null: false

      add :matched_message_id,
          references(:messages, type: :uuid, on_delete: :restrict),
          null: false

      add :evidence, :binary, null: false
      add :confidence, :float, null: false
      add :assignee_user_id, references(:users, type: :uuid, on_delete: :nilify_all)
      add :status, :text, null: false, default: "open"
      add :acknowledged_at, :utc_datetime_usec
      add :resolved_at, :utc_datetime_usec
      add :resolution, :text
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:handoff_cases, [:conversation_id],
             where: "status IN ('open', 'acknowledged')",
             name: :one_open_handoff_per_conversation
           )

    create index(:handoff_cases, [:tenant_id, :status])
    create index(:handoff_cases, [:assignee_user_id, :status])

    create table(:notification_deliveries, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false

      add :handoff_case_id,
          references(:handoff_cases, type: :uuid, on_delete: :delete_all),
          null: false

      add :recipient_user_id,
          references(:users, type: :uuid, on_delete: :delete_all),
          null: false

      add :recipient_address, :binary
      add :channel, :text, null: false
      add :status, :text, null: false, default: "pending"
      add :attempts, :integer, null: false, default: 0
      add :last_error, :text
      add :delivered_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:notification_deliveries, [:handoff_case_id, :recipient_user_id, :channel])

    create index(:notification_deliveries, [:tenant_id, :status])

    # Per-LinkedIn-account action counters (account-scoped daily/weekly caps, .docs/05).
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

    # ---- Forced RLS on every tenant-scoped Plane A table (fail-closed, .docs/03) ----
    # The policy reads current_setting('app.current_tenant', true): unset ⇒ NULL ⇒ no
    # row matches, so a query outside a with_tenant block sees nothing rather than leaking.
    for table <- @tenant_tables do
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

  def down do
    # Drop children before parents so ON DELETE RESTRICT FKs never block a drop.
    drop table(:linkedin_action_counters)
    drop table(:notification_deliveries)
    drop table(:handoff_cases)
    drop table(:handoff_signals)
    drop table(:messages)
    drop table(:conversations)
    drop table(:prospect_intelligence)
    drop table(:workflow_states)
    drop table(:proxy_assignments)
    drop table(:action_counters)
    drop table(:drafts)
    drop table(:action_attempts)
    drop table(:campaigns)
    drop table(:prospects)
    drop table(:users_tokens)
    drop table(:users)
    drop table(:linkedin_accounts)
    drop table(:icps)

    Oban.Migration.down(version: 1)

    execute "DROP TRIGGER IF EXISTS events_no_update_delete ON events"
    drop table(:events)
    execute "DROP FUNCTION IF EXISTS events_reject_mutation()"
    drop table(:message_variants)
    drop table(:tenants)
  end
end
