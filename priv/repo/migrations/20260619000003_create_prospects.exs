defmodule Nerve.Repo.Migrations.CreateProspects do
  use Ecto.Migration

  # Plane A — Identity Plane (.docs/03). PII lives here and ONLY here, encrypted at
  # rest, isolated per tenant by FORCED Row-Level Security. The app role can never
  # bypass it; even the table owner is subject to the policy because of FORCE.
  def up do
    create table(:prospects, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("gen_random_uuid()")
      add :tenant_id, :uuid, null: false

      # PII / PII-adjacent — encrypted at rest via Cloak (stored as bytea).
      add :full_name, :binary
      add :linkedin_url, :binary, null: false
      add :email, :binary
      add :company_name, :binary
      add :title, :binary

      # Optional link to an external CRM record (Nerve syncs optionally; .docs/03).
      add :external_crm_ref, :text

      # The ONLY identifier that crosses into Plane B — HMAC-SHA256(tenant_secret, url).
      add :prospect_ref, :text, null: false

      # Structured, non-raw fit features (categorical/banded) fed to the scorer.
      add :fit_features, :map, null: false, default: %{}

      # Denormalized current scores + lifecycle (event log holds authoritative history).
      add :fit_score, :integer
      add :fit_band, :text
      add :warmth_score, :integer, null: false, default: 0
      add :status, :text, null: false, default: "suspect"
      add :connected, :boolean, null: false, default: false
      add :connection_sent_at, :utc_datetime_usec
      add :last_event_at, :utc_datetime_usec
      add :imported_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:prospects, [:tenant_id])
    create unique_index(:prospects, [:prospect_ref])
    create index(:prospects, [:tenant_id, :status])
    create index(:prospects, [:tenant_id, :fit_score])

    execute "ALTER TABLE prospects ENABLE ROW LEVEL SECURITY",
            "ALTER TABLE prospects DISABLE ROW LEVEL SECURITY"

    execute "ALTER TABLE prospects FORCE ROW LEVEL SECURITY",
            "ALTER TABLE prospects NO FORCE ROW LEVEL SECURITY"

    execute """
            CREATE POLICY tenant_isolation ON prospects
              FOR ALL
              USING      (tenant_id = current_setting('app.current_tenant', true)::uuid)
              WITH CHECK (tenant_id = current_setting('app.current_tenant', true)::uuid)
            """,
            "DROP POLICY tenant_isolation ON prospects"

    # Least privilege: app role gets DML, never ownership / BYPASSRLS.
    execute "GRANT SELECT, INSERT, UPDATE, DELETE ON prospects TO nerve_app",
            "REVOKE ALL ON prospects FROM nerve_app"
  end

  def down, do: drop(table(:prospects))
end
