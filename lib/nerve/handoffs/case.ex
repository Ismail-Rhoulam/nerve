defmodule Nerve.Handoffs.Case do
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(open acknowledged resolved)
  # Only resolutions Conversations.resolve!/Workflows.resolve_handoff! actually
  # implement. `reassign` is not wired end-to-end yet, so accepting it here would
  # crash downstream — add it back only when the full path exists.
  @resolutions ~w(resume freeze complete)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "handoff_cases" do
    field :tenant_id, :binary_id
    field :conversation_id, :binary_id
    field :handoff_signal_id, :binary_id
    field :signal_version, :integer
    field :matched_message_id, :binary_id
    field :evidence, Nerve.EncryptedBinary, redact: true
    field :confidence, :float
    field :assignee_user_id, :binary_id
    field :status, :string, default: "open"
    field :acknowledged_at, :utc_datetime_usec
    field :resolved_at, :utc_datetime_usec
    field :resolution, :string
    timestamps(type: :utc_datetime_usec)
  end

  def create_changeset(case_record, attrs) do
    case_record
    |> cast(attrs, [
      :tenant_id,
      :conversation_id,
      :handoff_signal_id,
      :signal_version,
      :matched_message_id,
      :evidence,
      :confidence,
      :assignee_user_id
    ])
    |> validate_required([
      :tenant_id,
      :conversation_id,
      :handoff_signal_id,
      :signal_version,
      :matched_message_id,
      :evidence,
      :confidence,
      :assignee_user_id
    ])
    |> validate_inclusion(:status, @statuses)
    |> validate_number(:confidence, greater_than_or_equal_to: 0.0, less_than_or_equal_to: 1.0)
    |> put_change(:status, "open")
    |> unique_constraint(:conversation_id, name: :one_open_handoff_per_conversation)
    |> unique_constraint([:tenant_id, :matched_message_id],
      name: :handoff_cases_one_per_inbound_message
    )
  end

  def acknowledge_changeset(case_record) do
    case_record
    |> change(status: "acknowledged", acknowledged_at: DateTime.utc_now())
    |> validate_inclusion(:status, @statuses)
  end

  def reassign_changeset(case_record, assignee_user_id) do
    case_record
    |> change(assignee_user_id: assignee_user_id)
    |> validate_required([:assignee_user_id])
    |> validate_inclusion(:status, ["open", "acknowledged"])
  end

  def resolve_changeset(case_record, resolution) when resolution in @resolutions do
    case_record
    |> change(status: "resolved", resolution: resolution, resolved_at: DateTime.utc_now())
    |> validate_inclusion(:status, @statuses)
  end
end
