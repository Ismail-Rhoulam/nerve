defmodule Nerve.Prospects do
  @moduledoc """
  Plane A prospect identity + lifecycle. Every function runs inside the forced-RLS
  tenant context (`Nerve.Tenancy.with_tenant/2`), so a query that forgets to filter
  still only sees the tenant's rows. Importing a suspect also emits the
  `suspect_imported` Plane B event (through the gate) so the flywheel logs from day one.
  """
  use Boundary,
    deps: [Nerve, Nerve.Repo, Nerve.Tenancy, Nerve.Events],
    exports: [Prospect, Intelligence]

  import Ecto.Query
  alias Nerve.Repo
  alias Nerve.Tenancy
  alias Nerve.Tenancy.Tenant
  alias Nerve.Prospects.Prospect
  alias Nerve.Prospects.Intelligence
  alias Nerve.Events

  @doc """
  Imports a suspect into Plane A and logs `suspect_imported`. `attrs` carries PII
  (full_name, linkedin_url, …) plus structured `fit_features`. The prospect_ref is
  derived here from the tenant secret — callers never compute it.
  """
  @spec import_suspect(Tenant.t(), map()) :: {:ok, Prospect.t()} | {:error, Ecto.Changeset.t()}
  def import_suspect(%Tenant{} = tenant, attrs) do
    linkedin_url = attrs[:linkedin_url] || attrs["linkedin_url"]
    ref = Tenancy.prospect_ref(tenant, to_string(linkedin_url))

    result =
      Tenancy.with_tenant(tenant, fn ->
        %Prospect{}
        |> Prospect.import_changeset(
          attrs
          |> stringify_keys()
          |> Map.merge(%{
            "tenant_id" => tenant.id,
            "prospect_ref" => ref,
            "imported_at" => DateTime.utc_now()
          })
        )
        |> Repo.insert()
      end)

    with {:ok, prospect} <- result do
      Events.append(%{
        tenant: tenant,
        prospect_ref: prospect.prospect_ref,
        event_type: "suspect_imported",
        payload: %{"source" => "import"}
      })

      {:ok, prospect}
    end
  end

  @doc "Lists prospects for a tenant, optionally filtered by status, ordered by fit then warmth."
  @spec list(Tenant.t(), keyword()) :: [Prospect.t()]
  def list(%Tenant{} = tenant, opts \\ []) do
    Tenancy.with_tenant(tenant, fn ->
      Prospect
      |> maybe_filter_status(opts[:status])
      |> order_by([p], desc: p.fit_score, desc: p.warmth_score)
      |> Repo.all()
    end)
  end

  @spec get!(Tenant.t(), Ecto.UUID.t()) :: Prospect.t()
  def get!(%Tenant{} = tenant, id) do
    Tenancy.with_tenant(tenant, fn -> Repo.get!(Prospect, id) end)
  end

  def get_by_ref(%Tenant{} = tenant, prospect_ref) do
    Tenancy.with_tenant(tenant, fn -> Repo.get_by(Prospect, prospect_ref: prospect_ref) end)
  end

  @doc "Stores a sourced prospect fact in Plane A with capture and freshness metadata."
  def add_intelligence(%Tenant{id: tenant_id}, %Prospect{tenant_id: prospect_tenant_id}, _attrs)
      when tenant_id != prospect_tenant_id,
      do: {:error, :tenant_mismatch}

  def add_intelligence(%Tenant{} = tenant, %Prospect{} = prospect, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      %Intelligence{}
      |> Intelligence.changeset(
        attrs
        |> stringify_keys()
        |> Map.merge(%{
          "tenant_id" => tenant.id,
          "prospect_id" => prospect.id,
          "captured_at" => attrs[:captured_at] || attrs["captured_at"] || DateTime.utc_now()
        })
      )
      |> Repo.insert()
    end)
  end

  @doc "Lists a prospect's intelligence, newest evidence first."
  def list_intelligence(%Tenant{} = tenant, %Prospect{} = prospect) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from i in Intelligence,
          where: i.prospect_id == ^prospect.id,
          order_by: [desc: i.captured_at]
      )
    end)
  end

  @doc "True if a suspect with this prospect_ref already exists (dedup before import)."
  @spec suspect_exists?(Tenant.t(), String.t()) :: boolean()
  def suspect_exists?(%Tenant{} = tenant, prospect_ref) when is_binary(prospect_ref) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.exists?(from p in Prospect, where: p.prospect_ref == ^prospect_ref)
    end)
  end

  @doc "Applies fresh Fit/Warmth scores + band to the prospect (denormalized current values)."
  @spec apply_scores(Tenant.t(), Prospect.t(), map()) ::
          {:ok, Prospect.t()} | {:error, Ecto.Changeset.t()}
  def apply_scores(%Tenant{} = tenant, %Prospect{} = prospect, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      prospect |> Prospect.score_changeset(attrs) |> Repo.update()
    end)
  end

  @doc "Transitions lifecycle state (status/connected/timestamps)."
  @spec update_lifecycle(Tenant.t(), Prospect.t(), map()) ::
          {:ok, Prospect.t()} | {:error, Ecto.Changeset.t()}
  def update_lifecycle(%Tenant{} = tenant, %Prospect{} = prospect, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      prospect |> Prospect.lifecycle_changeset(attrs) |> Repo.update()
    end)
  end

  @doc "Prospects eligible for the day's action queue: current ICP threshold met, not terminal."
  @spec actionable(Tenant.t()) :: [Prospect.t()]
  def actionable(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from p in Prospect,
          where:
            p.fit_score >= fragment("COALESCE(?, 70)", p.fit_threshold) and
              p.status in ["suspect", "qualified", "engaging", "warm"],
          order_by: [desc: p.fit_score, desc: p.warmth_score]
      )
    end)
  end

  defp maybe_filter_status(query, nil), do: query
  defp maybe_filter_status(query, status), do: where(query, [p], p.status == ^status)

  defp stringify_keys(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
