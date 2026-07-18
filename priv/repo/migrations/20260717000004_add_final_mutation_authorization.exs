defmodule Nerve.Repo.Migrations.AddFinalMutationAuthorization do
  use Ecto.Migration

  def change do
    alter table(:action_attempts) do
      add :authorized_at, :utc_datetime_usec
    end
  end
end
