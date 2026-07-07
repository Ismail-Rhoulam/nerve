defmodule Nerve.Prospects do
  @moduledoc """
  Plane A prospect identity + lifecycle. Every function runs inside the forced-RLS
  tenant context (`Nerve.Tenancy.with_tenant/2`), so a query that forgets to filter
  still only sees the tenant's rows. Importing a suspect also emits the
  `suspect_imported` Plane B event (through the gate) so the flywheel logs from day one.
  """
  use Boundary,
    deps: [Nerve, Nerve.Repo, Nerve.Tenancy, Nerve.Events],
    exports: [Prospect]

  import Ecto.Query
  alias Nerve.Repo
  alias Nerve.Tenancy
  alias Nerve.Tenancy.Tenant
  alias Nerve.Prospects.Prospect
  alias Nerve.Events

  @fit_threshold 50
  @warmth_threshold 40
  @terminal_statuses ~w(discarded frozen sql)

  @doc """
  Imports a suspect into Plane A and logs `suspect_imported`. `attrs` carries PII
  (full_name, linkedin_url, …) plus structured `fit_features`. The prospect_ref is
  derived here from the tenant secret — callers never compute it.
  """
  @spec import_suspect(Tenant.t(), map()) :: {:ok, Prospect.t()} | {:error, Ecto.Changeset.t()}
  def import_suspect(%Tenant{} = tenant, attrs) do
    linkedin_url = attrs[:linkedin_url] || attrs["linkedin_url"]
    ref = Tenancy.prospect_ref(tenant, to_string(linkedin_url))
    source_payload = import_source_payload(attrs)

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
        payload: source_payload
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

  @doc "Prospects eligible for the day's action queue: Fit ≥ 50, not discarded/frozen/sql."
  @spec actionable(Tenant.t()) :: [Prospect.t()]
  def actionable(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from p in Prospect,
          where: p.fit_score >= 50 and p.status in ["suspect", "qualified", "engaging", "warm"],
          order_by: [desc: p.fit_score, desc: p.warmth_score]
      )
    end)
  end

  @doc "Prospects ready for CRM handoff, scoped to the tenant workspace."
  @spec crm_handoff_queue(Tenant.t()) :: [Prospect.t()]
  def crm_handoff_queue(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from p in Prospect,
          where: p.status == "sql",
          order_by: [desc: p.last_event_at, desc: p.fit_score, desc: p.warmth_score]
      )
    end)
  end

  @doc """
  Returns prospects as operator-ready priority entries.

  Each entry explains why the prospect is where it is in the queue and what the
  next human-safe action should be. Fit buys priority, but the category still
  enforces the product rule: no outreach until Fit, Warmth, and connection all
  cross.
  """
  @spec priority_queue(Tenant.t(), keyword()) :: [map()]
  def priority_queue(%Tenant{} = tenant, opts \\ []) do
    tenant
    |> list()
    |> Enum.map(&priority_entry/1)
    |> maybe_filter_category(:low_fit, Keyword.get(opts, :include_low_fit, true))
    |> maybe_filter_category(:paused_or_done, Keyword.get(opts, :include_terminal, true))
    |> Enum.sort_by(fn entry ->
      {category_rank(entry.category), -entry.priority_score, entry.prospect.full_name || ""}
    end)
    |> maybe_limit(Keyword.get(opts, :limit, nil))
  end

  @doc "Builds the same priority entry used by the queue for one prospect."
  @spec priority_entry(Prospect.t()) :: map()
  def priority_entry(%Prospect{} = prospect) do
    category = priority_category(prospect)

    %{
      prospect: prospect,
      category: category,
      priority_score: priority_score(prospect),
      next_action: next_action(category, prospect),
      reason: reason(category, prospect)
    }
  end

  defp maybe_filter_status(query, nil), do: query
  defp maybe_filter_status(query, status), do: where(query, [p], p.status == ^status)

  @source_payload_keys ~w(source signal_type source_band discovery_reason)

  defp import_source_payload(attrs) do
    attrs
    |> fetch_payload()
    |> Map.new(fn {k, v} -> {to_string(k), normalize_label(v)} end)
    |> Map.take(@source_payload_keys)
    |> Map.put_new("source", "import")
  end

  defp fetch_payload(attrs) do
    cond do
      is_map(attrs[:source_payload]) -> attrs[:source_payload]
      is_map(attrs["source_payload"]) -> attrs["source_payload"]
      true -> %{"source" => attrs[:source] || attrs["source"] || "import"}
    end
  end

  defp normalize_label(nil), do: "unknown"

  defp normalize_label(value) do
    value
    |> to_string()
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "_")
    |> String.trim("_")
    |> case do
      "" -> "unknown"
      label -> label
    end
  end

  defp stringify_keys(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  defp priority_category(%Prospect{status: status}) when status in @terminal_statuses,
    do: :paused_or_done

  defp priority_category(%Prospect{} = prospect) do
    fit = prospect.fit_score || 0
    warmth = prospect.warmth_score || 0

    cond do
      fit < @fit_threshold or prospect.fit_band == "discard" ->
        :low_fit

      fit >= @fit_threshold and warmth >= @warmth_threshold and prospect.connected ->
        :ready_for_outreach

      not prospect.connected ->
        :needs_connection

      true ->
        :warming_up
    end
  end

  defp priority_score(%Prospect{} = prospect) do
    fit = prospect.fit_score || 0
    warmth = prospect.warmth_score || 0

    fit * 2 + warmth + band_bonus(prospect.fit_band) + connected_bonus(prospect.connected)
  end

  defp band_bonus("priority"), do: 20
  defp band_bonus("standard"), do: 5
  defp band_bonus(_), do: 0

  defp connected_bonus(true), do: 10
  defp connected_bonus(false), do: 0

  defp category_rank(:ready_for_outreach), do: 0
  defp category_rank(:needs_connection), do: 1
  defp category_rank(:warming_up), do: 2
  defp category_rank(:low_fit), do: 3
  defp category_rank(:paused_or_done), do: 4

  defp next_action(:ready_for_outreach, _prospect), do: "Draft outreach message"

  defp next_action(:needs_connection, %Prospect{connection_sent_at: sent_at})
       when not is_nil(sent_at),
       do: "Wait for connection acceptance"

  defp next_action(:needs_connection, %Prospect{status: "suspect"}),
    do: "Start engagement sequence"

  defp next_action(:needs_connection, _prospect), do: "Continue engagement toward connection"
  defp next_action(:warming_up, _prospect), do: "Keep warming and log inbound signals"
  defp next_action(:low_fit, _prospect), do: "Do not spend LinkedIn actions"
  defp next_action(:paused_or_done, _prospect), do: "No prospecting action"

  defp reason(:ready_for_outreach, %Prospect{} = prospect) do
    "Fit #{prospect.fit_score} and Warmth #{prospect.warmth_score} crossed; connection is live."
  end

  defp reason(:needs_connection, %Prospect{connection_sent_at: sent_at} = prospect)
       when not is_nil(sent_at) do
    "Fit #{prospect.fit_score} is strong enough, but the connection request is still pending."
  end

  defp reason(:needs_connection, %Prospect{} = prospect) do
    "Fit #{prospect.fit_score} is strong enough; build engagement and request connection before outreach."
  end

  defp reason(:warming_up, %Prospect{} = prospect) do
    "Connection is live, but Warmth #{prospect.warmth_score} is below #{@warmth_threshold}."
  end

  defp reason(:low_fit, %Prospect{} = prospect) do
    "Fit #{prospect.fit_score || 0} is below #{@fit_threshold}, so it should not consume the daily action budget."
  end

  defp reason(:paused_or_done, %Prospect{} = prospect) do
    "Status #{prospect.status}: no active prospecting action."
  end

  defp maybe_filter_category(entries, _category, true), do: entries

  defp maybe_filter_category(entries, category, false) do
    Enum.reject(entries, &(&1.category == category))
  end

  defp maybe_limit(entries, nil), do: entries

  defp maybe_limit(entries, limit) when is_integer(limit) and limit > 0,
    do: Enum.take(entries, limit)
end
