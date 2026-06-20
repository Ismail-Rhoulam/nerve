defmodule Nerve.Workflows.State do
  @moduledoc "Durable per-prospect workflow state (private to Workflows)."
  use Ecto.Schema
  import Ecto.Changeset

  # The engagement sequence (.docs/04 §3) plus terminal states. There is no auto
  # "comment" stage — comments are human-initiated (a human picks the post) and
  # posted only through the approval gate, never auto-dispatched.
  @stages ~w(follow like connect wait_warmth outreach outreach_send done sql frozen)

  @primary_key {:prospect_id, :binary_id, autogenerate: false}
  schema "workflow_states" do
    field :tenant_id, :binary_id
    field :stage, :string, default: "follow"
    field :next_action_at, :utc_datetime_usec
    field :paused, :boolean, default: false
    field :paused_reason, :string
    field :pending_draft_id, :binary_id
    field :attempts, :integer, default: 0
    timestamps(type: :utc_datetime_usec)
  end

  def stages, do: @stages

  def changeset(state, attrs) do
    state
    |> cast(attrs, [
      :prospect_id,
      :tenant_id,
      :stage,
      :next_action_at,
      :paused,
      :paused_reason,
      :pending_draft_id,
      :attempts
    ])
    |> validate_required([:prospect_id, :tenant_id, :stage])
    |> validate_inclusion(:stage, @stages)
  end
end
