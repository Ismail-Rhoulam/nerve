defmodule Nerve.Repo.Migrations.CreateDrafts do
  use Ecto.Migration

  # Outreach drafts (.docs/02). Plane A, forced-RLS: a draft's rendered body can
  # contain the prospect's name (a personalized message), so it is PII and lives
  # only in the identity plane. A draft becomes posted/sent ONLY via a human
  # approval action — the state machine enforces it (see Nerve.Outreach).
  def up do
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

    execute "ALTER TABLE drafts ENABLE ROW LEVEL SECURITY",
            "ALTER TABLE drafts DISABLE ROW LEVEL SECURITY"

    execute "ALTER TABLE drafts FORCE ROW LEVEL SECURITY",
            "ALTER TABLE drafts NO FORCE ROW LEVEL SECURITY"

    execute """
            CREATE POLICY tenant_isolation ON drafts
              FOR ALL
              USING      (tenant_id = current_setting('app.current_tenant', true)::uuid)
              WITH CHECK (tenant_id = current_setting('app.current_tenant', true)::uuid)
            """,
            "DROP POLICY tenant_isolation ON drafts"

    execute "GRANT SELECT, INSERT, UPDATE, DELETE ON drafts TO nerve_app",
            "REVOKE ALL ON drafts FROM nerve_app"
  end

  def down, do: drop(table(:drafts))
end
