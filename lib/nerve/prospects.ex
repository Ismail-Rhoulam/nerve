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
  @crm_pending_statuses ~w(pending failed)
  @crm_sync_event_types ~w(crm_sync_succeeded crm_sync_failed)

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

  @doc """
  Lists prospects for a tenant.

  PII fields are encrypted at rest, so free-text search is applied after the
  tenant-scoped load instead of trying to query encrypted columns directly.
  """
  @spec list(Tenant.t(), keyword()) :: [Prospect.t()]
  def list(%Tenant{} = tenant, opts \\ []) do
    filters = normalize_list_opts(opts)

    Tenancy.with_tenant(tenant, fn ->
      Prospect
      |> maybe_filter_status(filters.status)
      |> maybe_filter_fit_band(filters.fit_band)
      |> order_by([p], desc: p.fit_score, desc: p.warmth_score)
      |> Repo.all()
    end)
    |> filter_source_band(filters.source_band)
    |> filter_search(filters.query)
    |> sort_prospects(filters.sort)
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

  @doc "SQL prospects that still need CRM sync or retry."
  @spec crm_sync_queue(Tenant.t()) :: [Prospect.t()]
  def crm_sync_queue(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(
        from p in Prospect,
          where: p.status == "sql" and p.crm_sync_status in ^@crm_pending_statuses,
          order_by: [desc: p.last_event_at, desc: p.fit_score, desc: p.warmth_score]
      )
    end)
  end

  @doc """
  Returns recent CRM sync attempts for SQL-ready prospects, newest first.

  The returned rows combine the Plane A prospect used by operators with the
  append-only Plane B CRM sync audit event. Attempts are numbered per prospect,
  so a failed sync followed by a retry is visible as attempt 1 then attempt 2.
  """
  @spec crm_sync_activity(Tenant.t(), keyword()) :: [map()]
  def crm_sync_activity(%Tenant{} = tenant, opts \\ []) do
    limit = Keyword.get(opts, :limit, 12)
    history_limit = Keyword.get(opts, :history_limit, max(limit * 3, 20))

    tenant
    |> crm_handoff_queue()
    |> Enum.flat_map(fn prospect ->
      prospect.prospect_ref
      |> Events.history(limit: history_limit)
      |> Enum.filter(&(&1.event_type in @crm_sync_event_types))
      |> Enum.map(&{prospect, &1})
    end)
    |> annotate_crm_attempts()
    |> Enum.sort_by(fn row -> unix_microsecond(row.event.occurred_at) end, :desc)
    |> Enum.take(limit)
  end

  @doc """
  Marks a prospect as SQL-ready and emits the durable CRM handoff audit event.

  The prospect keeps the optional `external_crm_ref` in Plane A. The Plane B event
  only receives non-sensitive labels, so analytics can count handoffs without
  learning CRM object ids or prospect identity.
  """
  @spec mark_sql_handoff(Tenant.t(), Prospect.t(), map()) ::
          {:ok, Prospect.t()} | {:error, term()}
  def mark_sql_handoff(%Tenant{} = tenant, %Prospect{} = prospect, attrs \\ %{}) do
    attrs = stringify_keys(attrs)
    now = DateTime.utc_now()

    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)

      prospect = Repo.get!(Prospect, prospect.id)

      updated =
        update_crm_handoff!(
          prospect,
          Map.merge(attrs, %{
            "status" => "sql",
            "last_event_at" => now,
            "external_crm_ref" => blank_to_nil(attrs["external_crm_ref"]),
            "crm_system" => normalize_label(attrs["crm_system"] || "unspecified"),
            "crm_sync_status" => handoff_sync_status(attrs),
            "crm_sync_error" => nil,
            "crm_synced_at" => handoff_synced_at(attrs, now)
          })
        )

      append_sql_handoff_event!(tenant, updated, attrs)
      updated
    end)
  end

  @doc "Records a successful CRM sync and writes a PII-safe audit event."
  @spec record_crm_sync_success(Tenant.t(), Prospect.t(), map()) ::
          {:ok, Prospect.t()} | {:error, term()}
  def record_crm_sync_success(%Tenant{} = tenant, %Prospect{} = prospect, attrs) do
    attrs = stringify_keys(attrs)
    now = DateTime.utc_now()

    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)

      prospect = Repo.get!(Prospect, prospect.id)

      updated =
        update_crm_sync!(
          prospect,
          Map.merge(attrs, %{
            "external_crm_ref" => blank_to_nil(attrs["external_crm_ref"]),
            "crm_system" =>
              normalize_label(attrs["crm_system"] || prospect.crm_system || "unspecified"),
            "crm_sync_status" => "synced",
            "crm_sync_error" => nil,
            "crm_synced_at" => now,
            "last_event_at" => now
          })
        )

      append_crm_sync_event!(tenant, updated, "crm_sync_succeeded", attrs)
      updated
    end)
  end

  @doc "Records a failed CRM sync attempt and writes a PII-safe audit event."
  @spec record_crm_sync_failure(Tenant.t(), Prospect.t(), map()) ::
          {:ok, Prospect.t()} | {:error, term()}
  def record_crm_sync_failure(%Tenant{} = tenant, %Prospect{} = prospect, attrs) do
    attrs = stringify_keys(attrs)
    now = DateTime.utc_now()

    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)

      prospect = Repo.get!(Prospect, prospect.id)

      updated =
        update_crm_sync!(
          prospect,
          Map.merge(attrs, %{
            "crm_system" =>
              normalize_label(attrs["crm_system"] || prospect.crm_system || "unspecified"),
            "crm_sync_status" => "failed",
            "crm_sync_error" => truncate_error(attrs["crm_sync_error"] || attrs["failure_kind"]),
            "crm_synced_at" => prospect.crm_synced_at,
            "last_event_at" => now
          })
        )

      append_crm_sync_event!(tenant, updated, "crm_sync_failed", attrs)
      updated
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
    filters = normalize_list_opts(opts)

    tenant
    |> list(opts)
    |> Enum.map(&priority_entry/1)
    |> maybe_filter_category(:low_fit, Keyword.get(opts, :include_low_fit, true))
    |> maybe_filter_category(:paused_or_done, Keyword.get(opts, :include_terminal, true))
    |> sort_priority_entries(filters.sort)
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
      reason: reason(category, prospect),
      decision: decision_brief(category, prospect)
    }
  end

  defp maybe_filter_status(query, nil), do: query
  defp maybe_filter_status(query, status), do: where(query, [p], p.status == ^status)

  defp maybe_filter_fit_band(query, nil), do: query
  defp maybe_filter_fit_band(query, fit_band), do: where(query, [p], p.fit_band == ^fit_band)

  @valid_statuses ~w(suspect qualified engaging warm sql frozen discarded)
  @valid_fit_bands ~w(priority standard discard)
  @valid_sorts ~w(priority fit warmth last_signal imported name)

  defp normalize_list_opts(opts) do
    %{
      query: clean_filter(option(opts, :query, [:q])),
      status: clean_allowed(option(opts, :status), @valid_statuses),
      fit_band: clean_allowed(option(opts, :fit_band), @valid_fit_bands),
      source_band: clean_filter(option(opts, :source_band)),
      sort: clean_sort(option(opts, :sort))
    }
  end

  defp option(opts, key, aliases \\ []) do
    Enum.find_value([key | aliases], fn candidate ->
      cond do
        Keyword.keyword?(opts) ->
          Keyword.get(opts, candidate)

        is_map(opts) ->
          Map.get(opts, candidate) || Map.get(opts, to_string(candidate))

        true ->
          nil
      end
    end)
  end

  defp clean_allowed(value, allowed) do
    value = clean_filter(value)
    if value in allowed, do: value
  end

  defp clean_sort(value) do
    value = clean_filter(value)
    if value in @valid_sorts, do: value, else: "priority"
  end

  defp clean_filter(value) when is_binary(value) do
    value
    |> String.trim()
    |> case do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp clean_filter(nil), do: nil
  defp clean_filter(value), do: value |> to_string() |> clean_filter()

  defp filter_source_band(prospects, nil), do: prospects

  defp filter_source_band(prospects, source_band) do
    Enum.filter(prospects, &(feature(&1, "source_band") == source_band))
  end

  defp filter_search(prospects, nil), do: prospects

  defp filter_search(prospects, query) do
    query = String.downcase(query)

    Enum.filter(prospects, fn prospect ->
      prospect
      |> searchable_values()
      |> Enum.any?(&contains_query?(&1, query))
    end)
  end

  defp searchable_values(%Prospect{} = prospect) do
    [
      prospect.full_name,
      prospect.company_name,
      prospect.title,
      prospect.email,
      prospect.linkedin_url,
      feature(prospect, "signal_type"),
      feature(prospect, "source_band"),
      feature(prospect, "discovery_reason")
    ]
  end

  defp contains_query?(nil, _query), do: false

  defp contains_query?(value, query) do
    value
    |> to_string()
    |> String.downcase()
    |> String.contains?(query)
  end

  defp sort_prospects(prospects, "fit") do
    Enum.sort_by(prospects, &{-score(&1.fit_score), -score(&1.warmth_score), name_key(&1)})
  end

  defp sort_prospects(prospects, "warmth") do
    Enum.sort_by(prospects, &{-score(&1.warmth_score), -score(&1.fit_score), name_key(&1)})
  end

  defp sort_prospects(prospects, "last_signal") do
    Enum.sort_by(
      prospects,
      &{-timestamp(&1.last_event_at), -score(&1.warmth_score), name_key(&1)}
    )
  end

  defp sort_prospects(prospects, "imported") do
    Enum.sort_by(prospects, &{-timestamp(&1.imported_at), name_key(&1)})
  end

  defp sort_prospects(prospects, "name") do
    Enum.sort_by(prospects, &name_key/1)
  end

  defp sort_prospects(prospects, _sort) do
    Enum.sort_by(prospects, &{-score(&1.fit_score), -score(&1.warmth_score), name_key(&1)})
  end

  defp sort_priority_entries(entries, "fit") do
    Enum.sort_by(entries, fn entry ->
      {-score(entry.prospect.fit_score), -score(entry.prospect.warmth_score),
       name_key(entry.prospect)}
    end)
  end

  defp sort_priority_entries(entries, "warmth") do
    Enum.sort_by(entries, fn entry ->
      {-score(entry.prospect.warmth_score), -score(entry.prospect.fit_score),
       name_key(entry.prospect)}
    end)
  end

  defp sort_priority_entries(entries, "last_signal") do
    Enum.sort_by(entries, fn entry ->
      {-timestamp(entry.prospect.last_event_at), category_rank(entry.category),
       name_key(entry.prospect)}
    end)
  end

  defp sort_priority_entries(entries, "imported") do
    Enum.sort_by(entries, fn entry ->
      {-timestamp(entry.prospect.imported_at), category_rank(entry.category),
       name_key(entry.prospect)}
    end)
  end

  defp sort_priority_entries(entries, "name") do
    Enum.sort_by(entries, &name_key(&1.prospect))
  end

  defp sort_priority_entries(entries, _sort) do
    Enum.sort_by(entries, fn entry ->
      {category_rank(entry.category), -entry.priority_score, name_key(entry.prospect)}
    end)
  end

  defp score(nil), do: 0
  defp score(score), do: score

  defp timestamp(%DateTime{} = datetime), do: DateTime.to_unix(datetime, :microsecond)
  defp timestamp(_datetime), do: 0

  defp name_key(%Prospect{} = prospect), do: String.downcase(prospect.full_name || "")

  defp feature(%Prospect{fit_features: features}, "source_band") when is_map(features),
    do: Map.get(features, "source_band") || Map.get(features, :source_band)

  defp feature(%Prospect{fit_features: features}, "signal_type") when is_map(features),
    do: Map.get(features, "signal_type") || Map.get(features, :signal_type)

  defp feature(%Prospect{fit_features: features}, "discovery_reason") when is_map(features),
    do: Map.get(features, "discovery_reason") || Map.get(features, :discovery_reason)

  defp feature(%Prospect{fit_features: features}, key) when is_map(features),
    do: Map.get(features, key)

  defp feature(_prospect, _key), do: nil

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

  defp annotate_crm_attempts(entries) do
    entries
    |> Enum.sort_by(fn {_prospect, event} -> unix_microsecond(event.occurred_at) end)
    |> Enum.map_reduce(%{}, fn {prospect, event}, counts ->
      attempt = Map.get(counts, prospect.prospect_ref, 0) + 1

      {
        crm_activity_row(prospect, event, attempt),
        Map.put(counts, prospect.prospect_ref, attempt)
      }
    end)
    |> elem(0)
  end

  defp crm_activity_row(%Prospect{} = prospect, event, attempt) do
    payload = event.payload || %{}

    %{
      prospect: prospect,
      event: event,
      attempt: attempt,
      crm_system: payload["crm_system"] || prospect.crm_system || "unspecified",
      action: payload["crm_action"] || "upsert",
      source: payload["source"] || "unknown",
      result: payload["crm_result"] || crm_event_result(event.event_type),
      ref_state: payload["crm_ref_state"] || crm_ref_state(prospect),
      failure_kind: payload["failure_kind"] || "none"
    }
  end

  defp crm_event_result("crm_sync_succeeded"), do: "synced"
  defp crm_event_result("crm_sync_failed"), do: "failed"
  defp crm_event_result(_event_type), do: "unknown"

  defp crm_ref_state(%Prospect{} = prospect) do
    if blank?(prospect.external_crm_ref), do: "pending_sync", else: "linked"
  end

  defp unix_microsecond(%DateTime{} = datetime), do: DateTime.to_unix(datetime, :microsecond)
  defp unix_microsecond(_datetime), do: 0

  defp update_crm_handoff!(%Prospect{} = prospect, attrs) do
    case prospect |> Prospect.crm_handoff_changeset(attrs) |> Repo.update() do
      {:ok, updated} -> updated
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp update_crm_sync!(%Prospect{} = prospect, attrs) do
    case prospect |> Prospect.crm_sync_changeset(attrs) |> Repo.update() do
      {:ok, updated} -> updated
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp append_sql_handoff_event!(%Tenant{} = tenant, %Prospect{} = prospect, attrs) do
    case Events.append(%{
           tenant: tenant,
           prospect_ref: prospect.prospect_ref,
           event_type: "sql_handoff",
           payload: sql_handoff_payload(attrs),
           fit_score: prospect.fit_score,
           warmth_score: prospect.warmth_score
         }) do
      {:ok, event} -> event
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp sql_handoff_payload(attrs) do
    crm_ref_state =
      if blank?(attrs["external_crm_ref"]),
        do: "pending_sync",
        else: "linked"

    %{
      "source" => normalize_label(attrs["source"] || "operator"),
      "handoff_reason" => normalize_label(attrs["reason"] || "manual_qualification"),
      "crm_system" => normalize_label(attrs["crm_system"] || "unspecified"),
      "crm_ref_state" => crm_ref_state
    }
  end

  defp append_crm_sync_event!(
         %Tenant{} = tenant,
         %Prospect{} = prospect,
         event_type,
         attrs
       ) do
    case Events.append(%{
           tenant: tenant,
           prospect_ref: prospect.prospect_ref,
           event_type: event_type,
           payload: crm_sync_payload(prospect, attrs),
           fit_score: prospect.fit_score,
           warmth_score: prospect.warmth_score
         }) do
      {:ok, event} -> event
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp crm_sync_payload(%Prospect{} = prospect, attrs) do
    %{
      "source" => normalize_label(attrs["source"] || "operator"),
      "crm_system" =>
        normalize_label(attrs["crm_system"] || prospect.crm_system || "unspecified"),
      "crm_action" => normalize_label(attrs["crm_action"] || "upsert"),
      "crm_result" => normalize_label(prospect.crm_sync_status || "unknown"),
      "crm_ref_state" =>
        if(blank?(prospect.external_crm_ref), do: "pending_sync", else: "linked"),
      "failure_kind" => normalize_label(attrs["failure_kind"] || "none")
    }
  end

  defp handoff_sync_status(attrs) do
    if blank?(attrs["external_crm_ref"]), do: "pending", else: "synced"
  end

  defp handoff_synced_at(attrs, now) do
    if blank?(attrs["external_crm_ref"]), do: nil, else: now
  end

  defp truncate_error(nil), do: nil

  defp truncate_error(error) do
    error
    |> to_string()
    |> String.slice(0, 240)
  end

  defp blank_to_nil(value) when is_binary(value) do
    value
    |> String.trim()
    |> case do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(value), do: value

  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(nil), do: true
  defp blank?(_value), do: false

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

  defp decision_brief(category, %Prospect{} = prospect) do
    %{
      action_level: action_level(category),
      summary: decision_summary(category, prospect),
      fit_reasons: fit_reasons(prospect),
      warmth_reasons: warmth_reasons(category, prospect),
      risk_flags: risk_flags(category, prospect)
    }
  end

  defp action_level(:ready_for_outreach), do: :act_now
  defp action_level(:needs_connection), do: :prepare
  defp action_level(:warming_up), do: :wait
  defp action_level(:low_fit), do: :hold
  defp action_level(:paused_or_done), do: :stop

  defp decision_summary(:ready_for_outreach, _prospect),
    do: "Ready: draft outreach and keep human approval before sending."

  defp decision_summary(:needs_connection, %Prospect{connection_sent_at: sent_at})
       when not is_nil(sent_at),
       do: "Wait: connection request is pending before message outreach."

  defp decision_summary(:needs_connection, _prospect),
    do: "Prepare: engage first, then request connection."

  defp decision_summary(:warming_up, _prospect),
    do: "Wait: keep logging inbound signals until Warmth crosses."

  defp decision_summary(:low_fit, _prospect),
    do: "Hold: Fit is too weak for the daily LinkedIn action budget."

  defp decision_summary(:paused_or_done, %Prospect{status: "sql"}),
    do: "Stop: prospect is already ready for CRM handoff."

  defp decision_summary(:paused_or_done, %Prospect{status: status}),
    do: "Stop: #{status} prospects should not consume action budget."

  defp fit_reasons(%Prospect{} = prospect) do
    features = prospect.fit_features || %{}

    [
      fit_band_reason(prospect.fit_band),
      feature_reason("Role", features["seniority"]),
      feature_reason("Signal", features["signal_type"]),
      feature_reason("Source", features["source_band"]),
      feature_reason("Why found", features["discovery_reason"])
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp fit_band_reason("priority"), do: "Priority ICP fit"
  defp fit_band_reason("standard"), do: "Standard ICP fit"
  defp fit_band_reason("discard"), do: "Weak ICP fit"
  defp fit_band_reason(_), do: nil

  defp feature_reason(_label, nil), do: nil
  defp feature_reason(label, value), do: "#{label}: #{humanize_label(value)}"

  defp warmth_reasons(category, %Prospect{} = prospect) do
    [
      connection_reason(prospect),
      warmth_score_reason(prospect.warmth_score || 0),
      last_event_reason(prospect.last_event_at),
      category_reason(category)
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp connection_reason(%Prospect{connected: true}), do: "Connection live"

  defp connection_reason(%Prospect{connection_sent_at: sent_at}) when not is_nil(sent_at),
    do: "Connection request pending"

  defp connection_reason(_prospect), do: "No connection yet"

  defp warmth_score_reason(score) when score >= @warmth_threshold,
    do: "Warmth crossed threshold"

  defp warmth_score_reason(score) when score > 0,
    do: "Warmth building from signals"

  defp warmth_score_reason(_score), do: "No warm signal yet"

  defp last_event_reason(nil), do: nil

  defp last_event_reason(%DateTime{} = last_event_at) do
    case DateTime.diff(DateTime.utc_now(), last_event_at, :day) do
      days when days <= 0 -> "Activity today"
      1 -> "Activity 1 day ago"
      days when days <= 14 -> "Activity #{days} days ago"
      _days -> "No recent activity"
    end
  end

  defp category_reason(:ready_for_outreach), do: "All outreach gates cleared"
  defp category_reason(:needs_connection), do: "Connection gate still open"
  defp category_reason(:warming_up), do: "Warmth gate still open"
  defp category_reason(:low_fit), do: "Fit gate failed"
  defp category_reason(:paused_or_done), do: "Workflow gate closed"

  defp risk_flags(category, %Prospect{} = prospect) do
    [
      terminal_risk(prospect.status),
      low_fit_risk(category),
      connection_risk(prospect),
      warmth_risk(category),
      stale_connection_risk(prospect)
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp terminal_risk("sql"), do: "Already marked SQL"
  defp terminal_risk("frozen"), do: "Workflow frozen"
  defp terminal_risk("discarded"), do: "Prospect discarded"
  defp terminal_risk(_status), do: nil

  defp low_fit_risk(:low_fit), do: "Low Fit: do not spend quota"
  defp low_fit_risk(_category), do: nil

  defp connection_risk(%Prospect{connected: false}), do: "Connection not accepted"
  defp connection_risk(_prospect), do: nil

  defp warmth_risk(:warming_up), do: "Warmth below outreach threshold"
  defp warmth_risk(_category), do: nil

  defp stale_connection_risk(%Prospect{
         connected: false,
         connection_sent_at: %DateTime{} = sent_at
       }) do
    if DateTime.diff(DateTime.utc_now(), sent_at, :day) >= 14 do
      "Connection pending more than 14 days"
    end
  end

  defp stale_connection_risk(_prospect), do: nil

  defp humanize_label(value) do
    value
    |> to_string()
    |> String.replace("_", " ")
    |> String.capitalize()
  end

  defp maybe_filter_category(entries, _category, true), do: entries

  defp maybe_filter_category(entries, category, false) do
    Enum.reject(entries, &(&1.category == category))
  end

  defp maybe_limit(entries, nil), do: entries

  defp maybe_limit(entries, limit) when is_integer(limit) and limit > 0,
    do: Enum.take(entries, limit)
end
