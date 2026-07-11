defmodule Nerve.Targeting do
  @moduledoc """
  ICP definitions (the onboarding output that drives discovery). RLS-scoped to the
  tenant. The Fit-filter half is the same vocabulary the scorer consumes; the
  signal half tells `Nerve.Discovery` where on LinkedIn to look.
  """
  use Boundary, deps: [Nerve, Nerve.Repo, Nerve.Tenancy], exports: [ICP]

  import Ecto.Query
  alias Nerve.{Repo, Tenancy}
  alias Nerve.Tenancy.Tenant
  alias Nerve.Targeting.ICP

  @spec create_icp(Tenant.t(), map()) :: {:ok, ICP.t()} | {:error, Ecto.Changeset.t()}
  def create_icp(%Tenant{} = tenant, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      %ICP{}
      |> ICP.changeset(stringify(attrs) |> Map.put("tenant_id", tenant.id))
      |> Repo.insert()
    end)
  end

  @spec update_icp(Tenant.t(), ICP.t(), map()) :: {:ok, ICP.t()} | {:error, Ecto.Changeset.t()}
  def update_icp(%Tenant{} = tenant, %ICP{} = icp, attrs) do
    Tenancy.with_tenant(tenant, fn -> icp |> ICP.changeset(stringify(attrs)) |> Repo.update() end)
  end

  @spec get_icp!(Tenant.t(), Ecto.UUID.t()) :: ICP.t()
  def get_icp!(%Tenant{} = tenant, id),
    do: Tenancy.with_tenant(tenant, fn -> Repo.get!(ICP, id) end)

  @spec list_active(Tenant.t()) :: [ICP.t()]
  def list_active(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(from i in ICP, where: i.status == "active", order_by: i.name)
    end)
  end

  @doc "Scores how ready an ICP is for useful discovery and explains gaps."
  @spec readiness(ICP.t()) :: map()
  def readiness(%ICP{} = icp) do
    targeting = icp.targeting || %{}
    signals = icp.signals || %{}

    checks = [
      check(:titles, "Target titles", present_list?(targeting["titles"]), 20),
      check(:seniority, "Minimum seniority", present?(targeting["seniority"]), 10),
      check(:industries, "Industries", present_list?(targeting["industries"]), 15),
      check(:geos, "Geographies", present_list?(targeting["geos"]), 10),
      check(
        :company_size,
        "Company size bands",
        present_list?(targeting["company_size_bands"]),
        10
      ),
      check(:post_urls, "Seed posts", present_list?(signals["post_urls"]), 15),
      check(:account_urls, "Seed accounts", present_list?(signals["account_urls"]), 10),
      check(:topics, "Topics", present_list?(signals["topics"]), 10)
    ]

    score =
      checks
      |> Enum.filter(& &1.ok)
      |> Enum.map(& &1.weight)
      |> Enum.sum()
      |> min(100)

    %{
      score: score,
      level: readiness_level(score),
      ready: score >= 60 and source_count(icp) > 0,
      strengths: checks |> Enum.filter(& &1.ok) |> Enum.map(& &1.label),
      gaps: checks |> Enum.reject(& &1.ok) |> Enum.map(& &1.label),
      recommendations: recommendations(checks),
      source_count: source_count(icp)
    }
  end

  @doc "Human-readable sourcing plan derived from the ICP signal sources."
  @spec sourcing_plan(ICP.t()) :: [map()]
  def sourcing_plan(%ICP{} = icp) do
    signals = icp.signals || %{}

    [
      plan_row(
        "post_engagers",
        "Post engagers",
        length(list(signals["post_urls"])),
        "Commenters and reactors on seed posts"
      ),
      plan_row(
        "account_activity",
        "Account activity",
        length(list(signals["account_urls"])),
        "People active around seed accounts"
      ),
      plan_row(
        "people_search",
        "Topic search",
        length(list(signals["topics"])),
        "Profiles matching ICP topics and filters"
      )
    ]
    |> Enum.filter(&(&1.count > 0))
  end

  @doc "Stamps when discovery last ran for an ICP."
  def mark_sourced(%Tenant{} = tenant, %ICP{} = icp) do
    Tenancy.with_tenant(tenant, fn ->
      icp |> Ecto.Changeset.change(last_sourced_at: DateTime.utc_now()) |> Repo.update()
    end)
  end

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  defp check(key, label, ok, weight), do: %{key: key, label: label, ok: ok, weight: weight}

  defp readiness_level(score) when score >= 80, do: :strong
  defp readiness_level(score) when score >= 60, do: :ready
  defp readiness_level(score) when score >= 40, do: :usable
  defp readiness_level(_score), do: :needs_work

  defp recommendations(checks) do
    checks
    |> Enum.reject(& &1.ok)
    |> Enum.take(3)
    |> Enum.map(fn check -> "Add #{String.downcase(check.label)}" end)
  end

  defp source_count(%ICP{} = icp) do
    signals = icp.signals || %{}
    Enum.sum(for key <- ~w(post_urls account_urls topics), do: length(list(signals[key])))
  end

  defp plan_row(method, label, count, description) do
    %{method: method, label: label, count: count, description: description}
  end

  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(nil), do: false
  defp present?(_value), do: true

  defp present_list?(value), do: list(value) != []

  defp list(nil), do: []
  defp list(values) when is_list(values), do: Enum.reject(values, &blank?/1)
  defp list(_value), do: []

  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(nil), do: true
  defp blank?(_value), do: false
end
