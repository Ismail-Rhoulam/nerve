defmodule Nerve.Repo.Migrations.AddEngagementPostToProspects do
  use Ecto.Migration

  def change do
    alter table(:prospects) do
      add :engagement_post_url, :binary
      add :engagement_post_source, :text
      add :engagement_post_observed_at, :utc_datetime_usec
    end
  end
end
