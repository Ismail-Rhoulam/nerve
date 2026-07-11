defmodule Nerve.Repo.Migrations.CreateConversationsHandoffsNotifications do
  use Ecto.Migration

  @tables ~w(conversations messages handoff_signals handoff_cases notification_deliveries)

  def up do
    execute "ALTER TABLE events DROP CONSTRAINT events_event_type_in_catalog"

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

    create table(:conversations, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :prospect_id, references(:prospects, type: :uuid, on_delete: :delete_all), null: false
      add :campaign_id, references(:campaigns, type: :uuid, on_delete: :nilify_all)
      add :linkedin_account_id, references(:linkedin_accounts, type: :uuid, on_delete: :nilify_all)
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
      add :conversation_id, references(:conversations, type: :uuid, on_delete: :delete_all), null: false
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
      add :conversation_id, references(:conversations, type: :uuid, on_delete: :delete_all), null: false
      add :handoff_signal_id, references(:handoff_signals, type: :uuid, on_delete: :restrict), null: false
      add :signal_version, :integer, null: false
      add :matched_message_id, references(:messages, type: :uuid, on_delete: :restrict), null: false
      add :evidence, :binary, null: false
      add :confidence, :float, null: false
      add :assignee_user_id, references(:users, type: :uuid, on_delete: :nilify_all)
      add :status, :text, null: false, default: "open"
      add :acknowledged_at, :utc_datetime_usec
      add :resolved_at, :utc_datetime_usec
      add :resolution, :text
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:handoff_cases, [:conversation_id], where: "status IN ('open', 'acknowledged')", name: :one_open_handoff_per_conversation)
    create index(:handoff_cases, [:tenant_id, :status])
    create index(:handoff_cases, [:assignee_user_id, :status])

    create table(:notification_deliveries, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false
      add :handoff_case_id, references(:handoff_cases, type: :uuid, on_delete: :delete_all), null: false
      add :recipient_user_id, references(:users, type: :uuid, on_delete: :delete_all), null: false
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

    for table <- @tables do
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
    drop table(:notification_deliveries)
    drop table(:handoff_cases)
    drop table(:handoff_signals)
    drop table(:messages)
    drop table(:conversations)

    execute "ALTER TABLE events DROP CONSTRAINT events_event_type_in_catalog"

    execute """
    ALTER TABLE events ADD CONSTRAINT events_event_type_in_catalog CHECK (event_type IN (
      'suspect_imported','fit_scored','followed','post_liked','comment_drafted',
      'comment_approved','comment_posted','comment_received_reply','connection_sent',
      'connection_accepted','profile_view_received','warmth_threshold_crossed',
      'message_sent','message_replied','reply_classified','sql_handoff','meeting_booked',
      'deal_won','deal_lost','account_warning','account_restricted'
    ))
    """
  end
end
