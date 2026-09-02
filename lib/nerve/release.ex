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

  @doc """
  Runs the real two-account proxy/session acceptance check from the deployed app
  container. Intended for `bin/nerve rpc`; raises so CI/pilot scripts fail closed.
  """
  def verify_linkedin_pilot(tenant_slug, account_ids_csv, rounds \\ 2) do
    tenant = Nerve.Tenancy.get_by_slug(tenant_slug) || raise "pilot tenant not found"

    account_ids =
      account_ids_csv
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)

    case Nerve.LinkedIn.verify_pilot_egress(tenant, account_ids, rounds) do
      {:ok, evidence} ->
        IO.puts(Jason.encode!(%{status: "passed", evidence: evidence}))
        evidence

      {:error, reason} ->
        raise "LinkedIn pilot verification failed: #{inspect(reason)}"
    end
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.load(@app)
  end
end
