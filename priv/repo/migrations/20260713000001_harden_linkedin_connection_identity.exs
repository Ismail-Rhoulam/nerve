defmodule Nerve.Repo.Migrations.HardenLinkedInConnectionIdentity do
  use Ecto.Migration

  def up do
    alter table(:linkedin_accounts) do
      add :locale, :text, null: false, default: "en-US"
    end

    alter table(:proxy_assignments) do
      add :linkedin_account_id,
          references(:linkedin_accounts, type: :uuid, on_delete: :delete_all)

      add :verified_egress_ip, :text
      add :verified_fingerprint, :text
      add :verified_timezone, :text
      add :verified_country, :text
      add :verified_at, :utc_datetime_usec
    end

    execute("""
    UPDATE proxy_assignments AS assignment
    SET linkedin_account_id = (
      SELECT id
      FROM linkedin_accounts
      WHERE tenant_id = assignment.tenant_id
      ORDER BY inserted_at, id
      LIMIT 1
    )
    """)

    execute("DELETE FROM proxy_assignments WHERE linkedin_account_id IS NULL")
    execute("ALTER TABLE proxy_assignments DROP CONSTRAINT proxy_assignments_pkey")
    execute("ALTER TABLE proxy_assignments ALTER COLUMN linkedin_account_id SET NOT NULL")
    execute("ALTER TABLE proxy_assignments ADD PRIMARY KEY (linkedin_account_id)")

    create index(:proxy_assignments, [:tenant_id])

    create unique_index(:proxy_assignments, [:verified_fingerprint],
             where: "status = 'active' AND verified_fingerprint IS NOT NULL",
             name: :proxy_assignments_one_active_fingerprint
           )
  end

  def down do
    drop_if_exists index(:proxy_assignments, [:verified_fingerprint],
                     name: :proxy_assignments_one_active_fingerprint
                   )

    drop_if_exists index(:proxy_assignments, [:tenant_id])
    execute("ALTER TABLE proxy_assignments DROP CONSTRAINT proxy_assignments_pkey")
    execute("ALTER TABLE proxy_assignments ADD PRIMARY KEY (tenant_id)")

    alter table(:proxy_assignments) do
      remove :verified_at
      remove :verified_country
      remove :verified_timezone
      remove :verified_fingerprint
      remove :verified_egress_ip
      remove :linkedin_account_id
    end

    alter table(:linkedin_accounts) do
      remove :locale
    end
  end
end
