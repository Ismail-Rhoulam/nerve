defmodule Nerve.Repo.Migrations.GrantEventsToApp do
  use Ecto.Migration

  def up do
    execute "GRANT SELECT, INSERT ON events TO nerve_app"
  end

  def down do
    execute "REVOKE SELECT, INSERT ON events FROM nerve_app"
  end
end
