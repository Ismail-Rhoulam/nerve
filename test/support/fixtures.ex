defmodule Nerve.Fixtures do
  @moduledoc "Test fixtures for tenants, operators, prospects, accounts, and campaigns."

  alias Nerve.{Accounts, Campaigns, LinkedIn, Prospects, Repo, Targeting, Tenancy}
  alias Nerve.LinkedIn.ProxyAssignment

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
          timezone: tenant.timezone,
          status: "paused",
          health_status: "unknown",
          warmup_started_on: Date.add(Date.utc_today(), -35)
        })
      )

    {:ok, _assignment} = LinkedIn.provision_proxy(tenant, account.id, "managed_gateway")
    account = LinkedIn.get_account!(tenant, account.id)
    hex = String.replace(account.id, "-", "")

    egress_ip =
      "2001:db8:#{String.slice(hex, 0, 4)}:#{String.slice(hex, 4, 4)}:" <>
        "#{String.slice(hex, 8, 4)}:#{String.slice(hex, 12, 4)}::1"

    fingerprint =
      :crypto.hash(:sha256, "#{account.id}:#{egress_ip}") |> Base.encode16(case: :lower)

    Tenancy.with_tenant(tenant, fn ->
      assignment = Repo.get!(ProxyAssignment, account.id)

      {:ok, _assignment} =
        assignment
        |> ProxyAssignment.changeset(%{
          verified_egress_ip: egress_ip,
          verified_fingerprint: fingerprint,
          verified_timezone: account.timezone,
          verified_country: "MA",
          verified_at: DateTime.utc_now(),
          verified_connection_version: account.connection_version
        })
        |> Repo.update()
    end)

    {:ok, account} =
      LinkedIn.update_account(tenant, account, %{status: "active", health_status: "healthy"})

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

  def intelligence_fixture(tenant, prospect, attrs \\ %{}) do
    now = DateTime.utc_now()

    {:ok, intelligence} =
      Prospects.add_intelligence(
        tenant,
        prospect,
        Enum.into(attrs, %{
          fact_type: "post",
          fact_data: %{
            "content" => "We are improving our revenue operations workflow.",
            "author_profile_url" => prospect.linkedin_url
          },
          source_type: "linkedin_post",
          source_url:
            "https://www.linkedin.com/feed/update/urn:li:activity:#{System.unique_integer([:positive])}/",
          captured_at: now,
          fresh_until: DateTime.add(now, 30, :day)
        })
      )

    intelligence
  end
end
