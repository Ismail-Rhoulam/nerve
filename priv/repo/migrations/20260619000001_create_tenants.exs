defmodule Nerve.Repo.Migrations.CreateTenants do
  use Ecto.Migration

  # The tenant registry + cell-routing table (.docs/06). Global system table keyed
  # by its own `id` — NOT tenant-isolated (routing must be resolvable before any
  # tenant context exists), so it deliberately carries no isolation column and no
  # RLS policy. Plane A tenant-scoped tables (prospects, …) reference tenants.id.
  def change do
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
  end
end
