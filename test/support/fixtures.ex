defmodule Nerve.Fixtures do
  @moduledoc "Test fixtures for tenants, operators, prospects, accounts, and campaigns."

  alias Nerve.{Accounts, Campaigns, LinkedIn, Prospects, Targeting, Tenancy}

  def unique_slug, do: "ws-#{System.unique_integer([:positive])}"

  def tenant_fixture(attrs \\ %{}) do
    {:ok, tenant} =
      attrs
      |> Enum.into(%{name: "Acme Pilot", slug: unique_slug(), timezone: "Europe/Madrid"})
      |> Tenancy.create_tenant()

    tenant
  end

  def user_fixture(tenant, attrs \\ %{}) do
    {:ok, user} =
      Accounts.register_user(
        tenant,
        Enum.into(attrs, %{
          email: "op-#{System.unique_integer([:positive])}@example.com",
          password: "correct horse battery"
        })
      )

    user
  end

  def linkedin_account_fixture(tenant, attrs \\ %{}) do
    {:ok, account} =
      LinkedIn.create_account(
        tenant,
        Enum.into(attrs, %{
          name: "Test account #{System.unique_integer([:positive])}",
          profile_url: "https://www.linkedin.com/in/test-#{System.unique_integer([:positive])}/",
          session_state: ~s({"cookies":[],"origins":[]}),
          proxy_url: "http://test-proxy.invalid:8000",
          timezone: tenant.timezone,
          status: "active",
          health_status: "healthy",
          warmup_started_on: Date.add(Date.utc_today(), -35)
        })
      )

    {:ok, account} = LinkedIn.update_connection(tenant, account, %{proxy_url: account.proxy_url})
    account
  end

  def icp_fixture(tenant, attrs \\ %{}) do
    {:ok, icp} =
      Targeting.create_icp(
        tenant,
        Enum.into(attrs, %{
          name: "ICP #{System.unique_integer([:positive])}",
          signals: %{"topics" => ["growth"]}
        })
      )

    icp
  end

  @doc """
  A draft campaign bound to a fresh (active/healthy) LinkedIn account. Pass
  `%{linkedin_account: account}` to bind an existing account, or any campaign attr
  (e.g. `automation_policy: "automatic"`) to override the defaults.
  """
  def campaign_fixture(tenant, attrs \\ %{}) do
    attrs = Enum.into(attrs, %{})
    account = Map.get(attrs, :linkedin_account) || linkedin_account_fixture(tenant)

    {:ok, campaign} =
      Campaigns.create_campaign(
        tenant,
        attrs
        |> Map.delete(:linkedin_account)
        |> Enum.into(%{
          linkedin_account_id: account.id,
          name: "Campaign #{System.unique_integer([:positive])}",
          offer: "A faster outbound workflow",
          voice: "Direct and helpful",
          cta: "Ask whether a short call is useful",
          automation_policy: "review_required"
        })
      )

    campaign
  end

  @doc "A campaign transitioned to `active` so it can drive prospect workflows."
  def active_campaign_fixture(tenant, attrs \\ %{}) do
    campaign = campaign_fixture(tenant, attrs)
    {:ok, active} = Campaigns.update_campaign(tenant, campaign, %{status: "active"})
    active
  end

  def prospect_fixture(tenant, attrs \\ %{}) do
    {:ok, prospect} =
      Prospects.import_suspect(
        tenant,
        Enum.into(attrs, %{
          full_name: "Jane Doe",
          linkedin_url: "https://www.linkedin.com/in/jane-#{System.unique_integer([:positive])}/",
          company_name: "Acme",
          title: "Head of Growth",
          fit_features: %{
            "role_match" => 1,
            "company_size_in_band" => 1,
            "industry_match" => 1,
            "geo_lang_match" => 1,
            "seniority" => "manager",
            "activity_level" => 1,
            "intent_signals" => 0.5
          }
        })
      )

    prospect
  end
end
