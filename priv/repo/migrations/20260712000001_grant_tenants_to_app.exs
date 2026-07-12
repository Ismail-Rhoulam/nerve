defmodule Nerve.Repo.Migrations.GrantTenantsToApp do
  use Ecto.Migration

  def up do
    execute "GRANT SELECT, INSERT, UPDATE ON tenants TO nerve_app"
  end

  def down do
    execute "REVOKE SELECT, INSERT, UPDATE ON tenants FROM nerve_app"
  end
end
