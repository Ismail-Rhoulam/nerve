defmodule Nerve.Outreach.Draft do
  @moduledoc """
  An outreach draft (private to `Nerve.Outreach`). The status field is the human
  approval gate: a draft can only reach `approved` (and then `dispatched`) through
  the context's approval function — never by a direct write.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @kinds ~w(comment message)
  @statuses ~w(pending approved dispatched rejected superseded)
  @reply_classes ~w(buying_intent positive neutral negative)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "drafts" do
    field :tenant_id, :binary_id
    field :prospect_id, :binary_id
    field :kind, :string
    field :status, :string, default: "pending"
    field :body, :string
    field :context_ref, :string
    field :evidence_refs, {:array, :binary_id}, default: []
    field :source_urls, {:array, :string}, default: []
    field :claims, :map, default: %{}
    field :target_url, Nerve.EncryptedBinary, redact: true
    field :target_owner_profile_url, Nerve.EncryptedBinary, redact: true
    field :target_intelligence_id, :binary_id
    field :content_hash, :string
    field :approved_content_hash, :string
    field :evidence_digest, :string
    field :policy_version, :integer, default: 1
    field :variant_id, :binary_id
    field :generated_by, :string, default: "stub"
    field :approved_by, :binary_id
    field :approved_at, :utc_datetime_usec
    field :dispatched_at, :utc_datetime_usec
    field :reply_body, :string
    field :reply_classification, :string
    field :authorization_version, :integer, default: 1

    timestamps(type: :utc_datetime_usec)
  end

  def kinds, do: @kinds
  def statuses, do: @statuses

  @doc false
  def create_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [
      :tenant_id,
      :prospect_id,
      :kind,
      :body,
      :context_ref,
      :evidence_refs,
      :source_urls,
      :claims,
      :target_url,
      :target_owner_profile_url,
      :target_intelligence_id,
      :content_hash,
      :evidence_digest,
      :policy_version,
      :variant_id,
      :generated_by
    ])
    |> validate_required([:tenant_id, :prospect_id, :kind, :body, :content_hash])
    |> validate_inclusion(:kind, @kinds)
    |> put_change(:status, "pending")
  end

  @doc """
  The ONLY transition into `approved` — the human approval gate (.docs/05). The
  body may be edited at approval time. Refuses to approve anything not `pending`.
  """
  def approval_changeset(%__MODULE__{status: "pending"} = draft, attrs, approver_id) do
    draft
    |> cast(attrs, [:body, :claims, :content_hash, :evidence_digest])
    |> validate_required([:body, :content_hash, :evidence_digest])
    |> put_change(:status, "approved")
    |> put_change(:approved_content_hash, value(attrs, :content_hash))
    |> put_change(:approved_by, approver_id)
    |> put_change(:approved_at, DateTime.utc_now())
    |> optimistic_lock(:authorization_version)
  end

  def approval_changeset(%__MODULE__{} = draft, _attrs, _approver_id) do
    draft
    |> change()
    |> add_error(:status, "only a pending draft can be approved")
  end

  @doc false
  def reject_changeset(%__MODULE__{} = draft, approver_id) do
    draft
    |> change(status: "rejected", approved_by: approver_id, approved_at: DateTime.utc_now())
    |> optimistic_lock(:authorization_version)
  end

  @doc false
  def dispatch_changeset(%__MODULE__{status: "approved"} = draft) do
    draft
    |> change(status: "dispatched", dispatched_at: DateTime.utc_now())
    |> optimistic_lock(:authorization_version)
  end

  def dispatch_changeset(%__MODULE__{status: "dispatched"} = draft), do: change(draft)

  def dispatch_changeset(%__MODULE__{} = draft) do
    draft |> change() |> add_error(:status, "only an approved draft can be dispatched")
  end

  @doc false
  def reply_changeset(%__MODULE__{} = draft, reply_body, classification)
      when classification in @reply_classes do
    change(draft, reply_body: reply_body, reply_classification: classification)
  end

  defp value(attrs, key), do: Map.get(attrs, key) || Map.get(attrs, to_string(key))
end
