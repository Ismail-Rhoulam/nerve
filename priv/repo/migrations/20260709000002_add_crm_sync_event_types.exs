defmodule Nerve.Repo.Migrations.AddCrmSyncEventTypes do
  use Ecto.Migration

  @old_event_types ~w(
    suspect_imported fit_scored followed post_liked comment_drafted
    comment_approved comment_posted comment_received_reply connection_sent
    connection_accepted profile_view_received warmth_threshold_crossed
    message_sent message_replied reply_classified sql_handoff meeting_booked
    deal_won deal_lost account_warning account_restricted
    workflow_started workflow_paused workflow_resumed workflow_frozen
  )

  @event_types @old_event_types ++ ~w(crm_sync_succeeded crm_sync_failed)

  def up do
    replace_catalog_constraint(@event_types)
  end

  def down do
    replace_catalog_constraint(@old_event_types)
  end

  defp replace_catalog_constraint(event_types) do
    execute "ALTER TABLE events DROP CONSTRAINT IF EXISTS events_event_type_in_catalog"

    create constraint(:events, :events_event_type_in_catalog,
             check: "event_type IN (#{Enum.map_join(event_types, ",", &"'#{&1}'")})"
           )
  end
end
