defmodule Nerve.Repo.Migrations.BindCommentTargetOwnership do
  use Ecto.Migration

  def change do
    alter table(:drafts) do
      add :target_owner_profile_url, :binary
    end
  end
end
