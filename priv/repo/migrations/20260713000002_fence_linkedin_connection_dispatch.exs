defmodule Nerve.Repo.Migrations.FenceLinkedInConnectionDispatch do
  use Ecto.Migration

  def change do
    alter table(:linkedin_accounts) do
      add :connection_version, :bigint, null: false, default: 1
    end

    alter table(:proxy_assignments) do
      add :verified_connection_version, :bigint
    end

    create unique_index(:proxy_assignments, [:verified_egress_ip],
             where: "status = 'active' AND verified_egress_ip IS NOT NULL",
             name: :proxy_assignments_one_active_egress
           )
  end
end
