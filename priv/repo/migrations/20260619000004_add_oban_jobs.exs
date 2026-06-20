defmodule Nerve.Repo.Migrations.AddObanJobs do
  use Ecto.Migration

  # Durable job queue on Postgres (no external broker, .docs/01). Owner creates the
  # tables; nerve_app gets DML via the default privileges set in priv/postgres/init.
  def up, do: Oban.Migration.up(version: 14)
  def down, do: Oban.Migration.down(version: 1)
end
