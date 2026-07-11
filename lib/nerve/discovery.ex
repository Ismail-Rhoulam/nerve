defmodule Nerve.Discovery do
  @moduledoc """
  Suspect discovery — turns an ICP into scored suspects (the missing top of the
  funnel). Leads with SIGNAL-BASED sourcing (harvest people engaging with the ICP's
  seed posts/accounts/topics — "better moments, not bigger lists"), with people-search
  as a fallback. Runs on a SEPARATE sourcing identity + rotating proxy (.docs/06),
  under its own daily cap, well below LinkedIn limits.

  Pipeline per candidate: dedup (the prospect_ref unique index) → LLM-classify the
  public profile into Fit features (signal informs activity/intent) → `import_suspect`
  → `score_fit`. Everything downstream of import already existed.
  """
  use Boundary,
    deps: [
      Nerve,
      Nerve.Repo,
      Nerve.Tenancy,
      Nerve.Targeting,
      Nerve.Prospects,
      Nerve.Scoring,
      Nerve.LLM,
      Nerve.Events
    ],
    exports: [Client]

  require Logger
  alias Nerve.{Tenancy, Targeting, Prospects, Scoring, LLM, Events}
  alias Nerve.Discovery.Client
  alias Nerve.Tenancy.Tenant
  alias Nerve.Targeting.ICP

  @doc """
  Runs discovery for one ICP. Harvests candidates from its signal sources up to the
  remaining daily source budget, imports the fresh ones as Fit-scored suspects, and
  returns a summary. `dry_run` flows to the worker (navigate but don't mutate).
  """
  @spec run(Tenant.t(), ICP.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def run(%Tenant{} = tenant, %ICP{} = icp, opts \\ []) do
    budget = remaining_budget(tenant, icp)

    if budget <= 0 do
      {:ok, %{discovered: 0, imported: 0, skipped: 0, reason: :daily_cap_reached}}
    else
      dry_run = Keyword.get(opts, :dry_run, false)
      candidates = harvest(tenant, icp, budget, dry_run)

      {imported, skipped} =
        candidates
        |> Enum.take(budget)
        |> Enum.reduce({0, 0}, fn candidate, {imp, skip} ->
          case import_candidate(tenant, icp, candidate) do
            :imported -> {imp + 1, skip}
            :skipped -> {imp, skip + 1}
          end
        end)

      Targeting.mark_sourced(tenant, icp)
      {:ok, %{discovered: length(candidates), imported: imported, skipped: skipped}}
    end
  end

  @doc "Returns the concrete sourcing jobs Discovery will run for an ICP."
  @spec source_jobs(ICP.t()) :: [{String.t(), map()}]
  def source_jobs(%ICP{} = icp) do
    sig = icp.signals || %{}

    post_cands =
      for url <- list(sig["post_urls"]),
          do: {"post_engagers", %{"post_url" => url, "include" => ["commenters", "reactors"]}}

    acct_cands =
      for url <- list(sig["account_urls"]),
          do: {"account_activity", %{"account_url" => url, "max_posts" => 5}}

    post_cands ++ acct_cands ++ search_jobs(sig, icp.targeting)
  end

  # --- Harvest across the ICP's signal sources (signal-based first) ----------
  defp harvest(_tenant, %ICP{} = icp, budget, dry_run) do
    session = icp.sourcing_session_id || "sourcing-#{icp.tenant_id}"
    proxy = sourcing_proxy_url()

    per_source = max(1, div(budget, 3))

    icp
    |> source_jobs()
    |> Enum.flat_map(fn {method, params} ->
      case Client.discover(method, session, proxy, params, per_source, dry_run) do
        {:ok, %{"candidates" => cands}} ->
          Enum.map(cands, &Map.put_new(&1, "source_method", method))

        {:error, reason} ->
          Logger.warning("discovery #{method} failed: #{inspect(reason)}")
          []
      end
    end)
    |> Enum.uniq_by(& &1["linkedin_url"])
  end

  defp search_jobs(signals, targeting) do
    case list(signals["topics"]) do
      [] ->
        []

      topics ->
        filters = %{
          "title" => list((targeting || %{})["titles"]),
          "industry" => list((targeting || %{})["industries"]),
          "geo" => list((targeting || %{})["geos"])
        }

        [{"people_search", %{"keywords" => Enum.join(topics, " OR "), "filters" => filters}}]
    end
  end

  # --- Import one candidate (dedup BEFORE insert to keep the tenant tx clean) -
  defp import_candidate(_tenant, _icp, %{"linkedin_url" => url}) when not is_binary(url),
    do: :skipped

  defp import_candidate(tenant, %ICP{} = icp, candidate) do
    ref = Tenancy.prospect_ref(tenant, candidate["linkedin_url"])

    if Prospects.suspect_exists?(tenant, ref) do
      :skipped
    else
      do_import_candidate(tenant, icp, candidate)
    end
  end

  defp do_import_candidate(tenant, %ICP{} = icp, candidate) do
    discovery = discovery_context(candidate)

    profile = %{
      "full_name" => candidate["full_name"],
      "title" => candidate["title"],
      "company" => candidate["company"],
      "headline" => candidate["headline"],
      "location" => candidate["location"]
    }

    fit_features =
      case LLM.classify_fit(profile, icp.targeting || %{}) do
        {:ok, ff} -> Map.merge(targeting_features(candidate, icp.targeting || %{}), ff)
        {:error, _} -> targeting_features(candidate, icp.targeting || %{})
      end
      |> Map.merge(signal_features(candidate["signal"]))
      |> Map.merge(discovery)

    attrs =
      %{
        full_name: candidate["full_name"],
        linkedin_url: candidate["linkedin_url"],
        company_name: candidate["company"],
        title: candidate["title"],
        fit_features: fit_features,
        source_payload: discovery
      }
      |> Map.merge(engagement_post_attrs(candidate, discovery))

    case Prospects.import_suspect(tenant, attrs) do
      {:ok, prospect} ->
        Scoring.score_fit(tenant, prospect)
        :imported

      {:error, %Ecto.Changeset{}} ->
        :skipped
    end
  end

  # The discovery signal directly informs activity + intent (they just engaged).
  defp signal_features(%{"type" => type}) when type in ["commented", "reacted", "posted"],
    do: %{"activity_level" => 1, "intent_signals" => 0.7}

  defp signal_features(_), do: %{"activity_level" => 1, "intent_signals" => 0.3}

  defp targeting_features(candidate, targeting) do
    %{
      "role_match" => match_any?(candidate["title"], targeting["titles"]),
      "company_size_in_band" => if(list(targeting["company_size_bands"]) == [], do: 1, else: 0.5),
      "industry_match" => match_any?(candidate["headline"], targeting["industries"]),
      "geo_lang_match" => match_any?(candidate["location"], targeting["geos"]),
      "seniority" => seniority(candidate["title"])
    }
  end

  defp match_any?(value, needles) do
    needles = list(needles)
    value = value |> to_string() |> String.downcase()

    cond do
      needles == [] ->
        1

      Enum.any?(needles, fn needle ->
        String.contains?(value, String.downcase(to_string(needle)))
      end) ->
        1

      true ->
        0
    end
  end

  defp seniority(title) do
    title = title |> to_string() |> String.downcase()

    cond do
      String.contains?(title, ["chief", "ceo", "cto", "cmo", "cfo", "founder", "owner"]) ->
        "c_level"

      String.contains?(title, ["vp", "vice president"]) ->
        "vp"

      String.contains?(title, ["head", "director"]) ->
        "director"

      String.contains?(title, ["manager", "lead"]) ->
        "manager"

      true ->
        "ic"
    end
  end

  defp discovery_context(candidate) do
    signal = candidate["signal"] || %{}
    source_method = candidate["source_method"]
    signal_type = signal_type(signal["type"], source_method)
    source_band = source_band(source_method)

    %{
      "source" => "linkedin_signal",
      "signal_type" => signal_type,
      "source_band" => source_band,
      "discovery_reason" => discovery_reason(signal_type, source_band),
      "signal_source_url" => signal["source_url"]
    }
  end

  defp engagement_post_attrs(candidate, discovery) do
    source_url = get_in(candidate, ["signal", "source_url"])

    if is_binary(source_url) and post_url?(source_url) do
      %{
        engagement_post_url: source_url,
        engagement_post_source:
          Enum.join(
            [
              discovery["source_band"],
              discovery["signal_type"],
              discovery["discovery_reason"]
            ],
            ":"
          ),
        engagement_post_observed_at: DateTime.utc_now()
      }
    else
      %{}
    end
  end

  defp post_url?(url) do
    uri = URI.parse(url)

    uri.scheme in ["http", "https"] and
      is_binary(uri.host) and
      String.ends_with?(String.downcase(uri.host), "linkedin.com") and
      is_binary(uri.path) and
      (String.contains?(uri.path, "/posts/") or
         String.contains?(uri.path, "/feed/update/") or
         String.contains?(uri.path, "activity-"))
  end

  defp signal_type(type, _method) when type in ["commented", "reacted", "posted"], do: type
  defp signal_type(_type, "account_activity"), do: "account_activity"
  defp signal_type(_type, "people_search"), do: "topic_search"
  defp signal_type(_type, _method), do: "unknown"

  defp source_band("post_engagers"), do: "post"
  defp source_band("account_activity"), do: "account"
  defp source_band("people_search"), do: "topic"
  defp source_band(_method), do: "unknown"

  defp discovery_reason("commented", "post"), do: "commented_on_seed_post"
  defp discovery_reason("reacted", "post"), do: "reacted_to_seed_post"
  defp discovery_reason("posted", "account"), do: "posted_from_seed_account"
  defp discovery_reason("account_activity", "account"), do: "active_on_seed_account"
  defp discovery_reason("topic_search", "topic"), do: "matched_topic_search"
  defp discovery_reason(_signal_type, _source_band), do: "matched_linkedin_signal"

  defp remaining_budget(tenant, %ICP{daily_source_cap: cap}) do
    used = Events.count_since(tenant, "suspect_imported", start_of_today())
    max(0, cap - used)
  end

  defp start_of_today do
    DateTime.utc_now() |> DateTime.to_date() |> DateTime.new!(~T[00:00:00], "Etc/UTC")
  end

  defp sourcing_proxy_url do
    seams = Application.fetch_env!(:nerve, :seams)
    seams[:sourcing_proxy_url] || seams[:proxy_gateway_url]
  end

  defp list(nil), do: []
  defp list(l) when is_list(l), do: l
  defp list(_), do: []
end
