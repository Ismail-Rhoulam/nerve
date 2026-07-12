defmodule Nerve.Repo.Migrations.GrantObanToApp do
  use Ecto.Migration

  def up do
    execute "GRANT SELECT, INSERT, UPDATE, DELETE ON oban_jobs TO nerve_app"
    execute "GRANT SELECT, INSERT, UPDATE, DELETE ON oban_peers TO nerve_app"
    execute "GRANT USAGE, SELECT ON SEQUENCE oban_jobs_id_seq TO nerve_app"
  end

  def down do
    execute "REVOKE USAGE, SELECT ON SEQUENCE oban_jobs_id_seq FROM nerve_app"
    execute "REVOKE SELECT, INSERT, UPDATE, DELETE ON oban_peers FROM nerve_app"
    execute "REVOKE SELECT, INSERT, UPDATE, DELETE ON oban_jobs FROM nerve_app"
  end
end
