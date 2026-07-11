defmodule NerveWeb.CampaignsLiveTest do
  use NerveWeb.ConnCase, async: false

  alias Nerve.Campaigns

  setup %{conn: conn} do
    tenant = tenant_fixture()
    user = user_fixture(tenant, %{role: "admin"})
    account = linkedin_account_fixture(tenant)
    icp = icp_fixture(tenant)

    %{
      conn: log_in_user(conn, tenant, user),
      tenant: tenant,
      account: account,
      icp: icp
    }
  end

  test "creates and activates a campaign bound to an ICP and healthy account", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/campaigns")

    html =
      render_submit(view, "save", %{
        "campaign" => %{
          "name" => "Founder outreach",
          "linkedin_account_id" => ctx.account.id,
          "icp_id" => ctx.icp.id,
          "offer" => "Safer LinkedIn outbound",
          "voice" => "Direct and helpful",
          "cta" => "Ask whether a short call is useful",
          "automation_policy" => "automatic",
          "max_followups" => "2",
          "followup_interval_days" => "3"
        }
      })

    assert html =~ "Campaign saved as draft."
    [campaign] = Campaigns.list_campaigns(ctx.tenant)
    assert campaign.icp_id == ctx.icp.id

    html = render_click(view, "activate", %{"id" => campaign.id})
    assert html =~ "Campaign activated."
    assert Campaigns.get_campaign!(ctx.tenant, campaign.id).status == "active"
  end

  test "refuses activation when the LinkedIn account is paused", ctx do
    campaign = campaign_fixture(ctx.tenant, %{linkedin_account: ctx.account})
    {:ok, _} = Nerve.LinkedIn.pause_account(ctx.tenant, ctx.account, "operator_pause")
    {:ok, view, _html} = live(ctx.conn, ~p"/campaigns")

    html = render_click(view, "activate", %{"id" => campaign.id})

    assert html =~ "Validate the LinkedIn account before activation."
    assert Campaigns.get_campaign!(ctx.tenant, campaign.id).status == "draft"
  end
end
