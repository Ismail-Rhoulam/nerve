defmodule Nerve.Release do
  @moduledoc """
  Release tasks invoked from the OCI image entrypoint (no Mix in a release).

  `migrate/0` runs migrations as the OWNER role: the entrypoint sets
  `NERVE_DB_ROLE=owner` so `config/runtime.exs` resolves `OWNER_DATABASE_URL`.
  The long-running app process, by contrast, boots with the `nerve_app` role and
  can therefore never bypass RLS (.docs/03).
  """
  @app :nerve

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  Runs the idempotent seeds (pilot workspace + first operator). Safe to re-run.
  Invoke via `bin/nerve rpc` (against the RUNNING node) so the Repo and the Cloak
  Vault are up — seeds encrypt the tenant secret.
  """
  def seed do
    Code.eval_file(Application.app_dir(@app, "priv/repo/seeds.exs"))
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.load(@app)
  end
end
