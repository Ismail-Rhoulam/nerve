defmodule Nerve.Fixtures do
  @moduledoc "Test fixtures for tenants, operators, and prospects."

  alias Nerve.{Accounts, LinkedIn, Tenancy, Prospects}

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
          session_state: ~s({"cookies":[]}),
          proxy_url: "http://test-proxy.invalid:8000",
          timezone: tenant.timezone,
          status: "active",
          health_status: "healthy",
          warmup_started_on: Date.add(Date.utc_today(), -35)
        })
      )

    account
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
