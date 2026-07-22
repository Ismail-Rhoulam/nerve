defmodule Nerve.Workflows.State do
  use Ecto.Schema
  import Ecto.Changeset

  @stages ~w(follow like comment connect wait_warmth outreach outreach_send followup_wait done frozen handed_off)
  @owners ~w(automation human)

  @primary_key {:prospect_id, :binary_id, autogenerate: false}
  schema "workflow_states" do
    field :tenant_id, :binary_id
    field :linkedin_account_id, :binary_id
    field :campaign_id, :binary_id
    field :conversation_id, :binary_id
    field :stage, :string, default: "follow"
    field :next_action_at, :utc_datetime_usec
    field :paused, :boolean, default: false
    field :paused_reason, :string
    field :pending_draft_id, :binary_id
    field :attempts, :integer, default: 0
    field :owner_type, :string, default: "automation"
    field :action_generation, :integer, default: 0
    field :current_action_attempt_id, :binary_id
    field :target_intelligence_id, :binary_id
    field :followup_count, :integer, default: 0
    field :followup_delay_days, :integer
    field :followup_scheduled_at, :utc_datetime_usec
    field :pending_kind, :string
    field :lock_version, :integer, default: 1
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(state, attrs) do
    state
    |> cast(attrs, [
      :prospect_id,
      :tenant_id,
      :linkedin_account_id,
      :campaign_id,
      :conversation_id,
      :stage,
      :next_action_at,
      :paused,
      :paused_reason,
      :pending_draft_id,
      :attempts,
      :owner_type,
      :action_generation,
      :current_action_attempt_id,
      :target_intelligence_id,
      :followup_count,
      :followup_delay_days,
      :followup_scheduled_at,
      :pending_kind
    ])
    |> validate_required([
      :prospect_id,
      :tenant_id,
      :linkedin_account_id,
      :campaign_id,
      :conversation_id,
      :stage,
      :owner_type
    ])
    |> validate_inclusion(:stage, @stages)
    |> validate_inclusion(:owner_type, @owners)
    |> validate_number(:followup_count, greater_than_or_equal_to: 0)
    |> validate_number(:followup_delay_days, greater_than_or_equal_to: 3)
    |> validate_inclusion(:pending_kind, ["initial", "followup"])
    |> optimistic_lock(:lock_version)
  end
end
