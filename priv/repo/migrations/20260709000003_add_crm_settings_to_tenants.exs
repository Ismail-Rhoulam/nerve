defmodule Nerve.Repo.Migrations.AddCrmSettingsToTenants do
  use Ecto.Migration

  def change do
    alter table(:tenants) do
      add :crm_provider, :text
      add :crm_api_base, :text
      add :crm_api_token, :binary
      add :crm_configured_at, :utc_datetime_usec
    end

    create index(:tenants, [:crm_provider])
  end
end
