defmodule Nerve.Campaigns.Campaign do
  @moduledoc "A campaign's account binding, message policy, and lifecycle."
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(draft active paused completed archived)
  @automation_policies ~w(automatic review_required)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "campaigns" do
    field :tenant_id, :binary_id
    field :linkedin_account_id, :binary_id
    field :icp_id, :binary_id
    field :name, :string
    field :offer, :string
    field :voice, :string
    field :cta, :string
    field :automation_policy, :string, default: "automatic"
    field :status, :string, default: "draft"
    field :max_followups, :integer, default: 2
    field :followup_interval_days, :integer, default: 3
    field :authorization_version, :integer, default: 1

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(campaign, attrs) do
    campaign
    |> cast(attrs, [
      :tenant_id,
      :linkedin_account_id,
      :icp_id,
      :name,
      :offer,
      :voice,
      :cta,
      :automation_policy,
      :status,
      :max_followups,
      :followup_interval_days
    ])
    |> validate_required([:tenant_id, :linkedin_account_id, :name, :offer, :voice, :cta])
    |> validate_inclusion(:automation_policy, @automation_policies)
    |> validate_inclusion(:status, @statuses)
    |> validate_number(:max_followups, greater_than_or_equal_to: 0, less_than_or_equal_to: 5)
    |> validate_number(:followup_interval_days,
      greater_than_or_equal_to: 3,
      less_than_or_equal_to: 5
    )
    |> optimistic_lock(:authorization_version)
    |> foreign_key_constraint(:linkedin_account_id,
      name: :campaigns_linkedin_account_tenant_fkey
    )
    |> foreign_key_constraint(:icp_id, name: :campaigns_icp_tenant_fkey)
  end
end
