defmodule Nerve.CampaignsTest do
  use Nerve.DataCase, async: false

  alias Nerve.{Campaigns, LinkedIn}

  setup do
    tenant = tenant_fixture()

    {:ok, account} =
      LinkedIn.create_account(tenant, %{name: "Founder", timezone: tenant.timezone})

    %{tenant: tenant, account: account}
  end

  test "creates a campaign bound to a LinkedIn account", %{tenant: tenant, account: account} do
    assert {:ok, campaign} =
             Campaigns.create_campaign(tenant, %{
               linkedin_account_id: account.id,
               name: "Growth leaders",
               offer: "A faster outbound workflow",
               voice: "Direct and helpful",
               cta: "Ask whether a short call is useful",
               automation_policy: "review_required",
               max_followups: 1
             })

    assert campaign.status == "draft"
    assert campaign.linkedin_account_id == account.id
    assert campaign.automation_policy == "review_required"
  end

  test "cannot bind a campaign to another tenant's account", %{tenant: tenant} do
    other = tenant_fixture()

    {:ok, other_account} =
      LinkedIn.create_account(other, %{name: "Other account", timezone: other.timezone})

    assert {:error, changeset} =
             Campaigns.create_campaign(tenant, %{
               linkedin_account_id: other_account.id,
               name: "Invalid",
               offer: "Offer",
               voice: "Voice",
               cta: "CTA"
             })

    assert errors_on(changeset).linkedin_account_id
  end

  test "validates automation policy and followup limits", %{tenant: tenant, account: account} do
    assert {:error, changeset} =
             Campaigns.create_campaign(tenant, %{
               linkedin_account_id: account.id,
               name: "Invalid",
               offer: "Offer",
               voice: "Voice",
               cta: "CTA",
               automation_policy: "unlimited",
               max_followups: 99,
               followup_interval_days: 1
             })

    errors = errors_on(changeset)
    assert errors.automation_policy
    assert errors.max_followups
    assert errors.followup_interval_days
  end

  test "accepts both hard cadence boundaries", %{tenant: tenant, account: account} do
    attrs = %{
      linkedin_account_id: account.id,
      offer: "Offer",
      voice: "Voice",
      cta: "CTA"
    }

    assert {:ok, minimum} =
             Campaigns.create_campaign(
               tenant,
               Map.merge(attrs, %{name: "Minimum cadence", followup_interval_days: 3})
             )

    assert minimum.followup_interval_days == 3

    assert {:ok, strictest} =
             Campaigns.create_campaign(
               tenant,
               Map.merge(attrs, %{name: "Strict cadence", followup_interval_days: 5})
             )

    assert strictest.followup_interval_days == 5
  end
end
