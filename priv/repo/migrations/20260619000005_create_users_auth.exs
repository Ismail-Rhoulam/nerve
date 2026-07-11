defmodule Nerve.Repo.Migrations.CreateUsersAuth do
  use Ecto.Migration

  # Operator accounts (the CMO/CEO running the pilot). Plane A, forced-RLS: an
  # operator is scoped to their tenant. Login is workspace-scoped (.docs/03 keeps
  # the email lookup inside tenant context), so a forced-RLS users table is correct
  # and there is no pre-context cross-tenant read.
  def up do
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

    for table <- ["users", "users_tokens"] do
      execute "ALTER TABLE #{table} ENABLE ROW LEVEL SECURITY",
              "ALTER TABLE #{table} DISABLE ROW LEVEL SECURITY"

      execute "ALTER TABLE #{table} FORCE ROW LEVEL SECURITY",
              "ALTER TABLE #{table} NO FORCE ROW LEVEL SECURITY"

      execute """
              CREATE POLICY tenant_isolation ON #{table}
                FOR ALL
                USING      (tenant_id = current_setting('app.current_tenant', true)::uuid)
                WITH CHECK (tenant_id = current_setting('app.current_tenant', true)::uuid)
              """,
              "DROP POLICY tenant_isolation ON #{table}"

      execute "GRANT SELECT, INSERT, UPDATE, DELETE ON #{table} TO nerve_app",
              "REVOKE ALL ON #{table} FROM nerve_app"
    end
  end

  def down do
    drop table(:users_tokens)
    drop table(:users)
  end
end
