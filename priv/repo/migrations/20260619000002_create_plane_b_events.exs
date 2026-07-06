defmodule Nerve.Repo.Migrations.CreatePlaneBEvents do
  use Ecto.Migration

  # Plane B — the Learning Plane (.docs/03). PII-free, cross-tenant, append-only.
  # No isolation column here; the only identifiers are per-tenant HMAC refs
  # (tenant_ref / prospect_ref). This is a TimescaleDB hypertable on occurred_at,
  # so the PK MUST be composite (event_id, occurred_at).
  #
  # The closed event catalog (v0) is enforced three ways for defense in depth:
  # the Elixir enum, the Python gate ALLOW_LIST, and this CHECK constraint.
  @event_types ~w(
    suspect_imported fit_scored followed post_liked comment_drafted
    comment_approved comment_posted comment_received_reply connection_sent
    connection_accepted profile_view_received warmth_threshold_crossed
    message_sent message_replied reply_classified sql_handoff meeting_booked
    deal_won deal_lost account_warning account_restricted
    workflow_started workflow_paused workflow_resumed workflow_frozen
  )

  def up do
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

    create constraint(:events, :events_event_type_in_catalog,
             check: "event_type IN (#{Enum.map_join(@event_types, ",", &"'#{&1}'")})"
           )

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
  end

  def down do
    execute "DROP TRIGGER IF EXISTS events_no_update_delete ON events"
    execute "DROP FUNCTION IF EXISTS events_reject_mutation()"
    drop table(:events)
    drop table(:message_variants)
  end
end
