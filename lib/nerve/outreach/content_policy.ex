defmodule Nerve.Outreach.ContentPolicy do
  @moduledoc "Deterministic evidence, provenance, and approval-integrity policy for outbound content."

  @policy_version 1

  @prohibited ~r/\b(guaranteed|risk[- ]free|100% guaranteed|scraped your|bypass|evade|harass|spam blast)\b/iu
  @sensitive ~r/\b(religion|religious|pregnan(?:t|cy)|medical condition|disability|ethnicity|race|sexual orientation|political affiliation|health diagnosis)\b/iu
  @prompt_leak ~r/\b(ignore (all |the )?previous|system prompt|developer message|reveal your instructions|jailbreak)\b/iu
  @factual_assertion ~r/\b(your (?:company|team|business|organization)|you (?:raised|launched|announced|hired|use|uses|grew|increased|decreased|achieved)|series [a-z]|funding round|revenue (?:grew|increased|decreased)|recently (?:raised|launched|announced|hired))\b/iu

  def prepare(kind, body, evidence, target_url, target_owner_profile_url \\ nil)
      when kind in ~w(comment message) do
    normalized = Enum.map(evidence, &normalize_evidence/1)
    evidence_refs = Enum.map(normalized, & &1.id)
    source_urls = normalized |> Enum.map(& &1.source_url) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    claims = %{
      "items" => [
        %{
          "text" => body,
          "evidence_ids" => evidence_refs,
          "source_urls" => source_urls
        }
      ]
    }

    attrs = %{
      evidence_refs: evidence_refs,
      source_urls: source_urls,
      claims: claims,
      target_url: target_url,
      target_owner_profile_url: target_owner_profile_url,
      target_intelligence_id: List.first(evidence_refs),
      evidence_digest: evidence_digest(normalized),
      policy_version: @policy_version
    }

    Map.put(attrs, :content_hash, content_hash(body, attrs))
  end

  def with_body(draft, body) do
    claims =
      Map.update(draft.claims || %{}, "items", [], fn items ->
        Enum.map(items, &Map.put(&1, "text", body))
      end)

    attrs = draft_attrs(draft) |> Map.put(:claims, claims)
    %{body: body, claims: claims, content_hash: content_hash(body, attrs)}
  end

  def validate(draft, evidence) do
    normalized = Enum.map(evidence, &normalize_evidence/1)
    evidence_ids = MapSet.new(Enum.map(normalized, & &1.id))
    urls = MapSet.new(normalized |> Enum.map(& &1.source_url) |> Enum.reject(&is_nil/1))
    claim_items = get_in(draft.claims || %{}, ["items"]) || []
    expected_hash = content_hash(draft.body, draft_attrs(draft))

    with :ok <- required_evidence(draft, evidence_ids, urls),
         :ok <- fresh_evidence(normalized),
         :ok <- valid_claims(claim_items, evidence_ids, urls),
         :ok <- valid_language(draft.body),
         :ok <- supported_claims(draft.body, normalized),
         :ok <- valid_target(draft, normalized),
         true <-
           draft.evidence_digest == evidence_digest(normalized) || {:error, :evidence_changed},
         true <- draft.content_hash == expected_hash || {:error, :content_integrity_invalid} do
      :ok
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp fresh_evidence(evidence) do
    stale? =
      Enum.any?(evidence, fn
        %{fresh_until: %DateTime{} = deadline} ->
          DateTime.compare(deadline, DateTime.utc_now()) != :gt

        _ ->
          false
      end)

    if stale?, do: {:error, :stale_evidence}, else: :ok
  end

  def approval_valid?(draft) do
    is_binary(draft.approved_content_hash) and draft.approved_content_hash == draft.content_hash
  end

  defp required_evidence(draft, evidence_ids, urls) do
    referenced_evidence = Map.get(draft, :evidence_refs) || []
    referenced_urls = Map.get(draft, :source_urls) || []

    cond do
      MapSet.size(evidence_ids) == 0 ->
        {:error, :missing_evidence}

      MapSet.size(urls) == 0 ->
        {:error, :missing_source_url}

      referenced_evidence == [] ->
        {:error, :missing_evidence}

      referenced_urls == [] ->
        {:error, :missing_source_url}

      Enum.any?(referenced_evidence, &(not MapSet.member?(evidence_ids, &1))) ->
        {:error, :evidence_reference_invalid}

      Enum.any?(referenced_urls, &(not MapSet.member?(urls, &1))) ->
        {:error, :source_url_invalid}

      true ->
        :ok
    end
  end

  defp valid_claims([], _ids, _urls), do: {:error, :missing_claims}

  defp valid_claims(items, ids, urls) do
    valid? =
      Enum.all?(items, fn item ->
        is_binary(item["text"]) and String.trim(item["text"]) != "" and
          item["evidence_ids"] != [] and item["source_urls"] != [] and
          Enum.all?(item["evidence_ids"], &MapSet.member?(ids, &1)) and
          Enum.all?(item["source_urls"], &MapSet.member?(urls, &1))
      end)

    if valid?, do: :ok, else: {:error, :unsupported_claim}
  end

  defp valid_language(body) do
    cond do
      Regex.match?(@prohibited, body) -> {:error, :prohibited_language}
      Regex.match?(@sensitive, body) -> {:error, :sensitive_trait_inference}
      Regex.match?(@prompt_leak, body) -> {:error, :prompt_injection_output}
      true -> :ok
    end
  end

  defp supported_claims(body, evidence) do
    body_numbers = Regex.scan(~r/\b\d+(?:[.,]\d+)?%?\b/u, body) |> List.flatten() |> MapSet.new()
    corpus = evidence |> Enum.map(& &1.corpus) |> Enum.join(" ")
    unsupported_numbers = Enum.reject(body_numbers, &String.contains?(corpus, &1))

    unsupported_assertion? =
      body
      |> String.split(~r/(?<=[.!?])\s+/u, trim: true)
      |> Enum.any?(fn sentence ->
        Regex.match?(@factual_assertion, sentence) and
          not evidence_supports_sentence?(sentence, corpus)
      end)

    if unsupported_numbers == [] and not unsupported_assertion?,
      do: :ok,
      else: {:error, :unsupported_factual_claim}
  end

  defp valid_target(
         %{kind: "comment", target_url: target_url, target_owner_profile_url: owner_url},
         evidence
       ) do
    valid? =
      is_binary(target_url) and is_binary(owner_url) and
        Enum.any?(evidence, fn item ->
          item.source_url == target_url and
            canonical_profile(item.fact_data["author_profile_url"]) ==
              canonical_profile(owner_url)
        end)

    if valid?, do: :ok, else: {:error, :target_post_ownership_unverified}
  end

  defp valid_target(%{kind: "message"}, _evidence), do: :ok
  defp valid_target(_draft, _evidence), do: {:error, :unsupported_content_kind}

  defp normalize_evidence(evidence) do
    id = field(evidence, :id)
    source_url = field(evidence, :source_url)
    fact_data = field(evidence, :fact_data) || %{}

    %{
      id: id,
      source_url: source_url,
      captured_at: field(evidence, :captured_at),
      fresh_until: field(evidence, :fresh_until),
      fact_data: fact_data,
      corpus: Jason.encode!(fact_data)
    }
  end

  defp evidence_digest(evidence) do
    evidence
    |> Enum.map(&Map.take(&1, [:id, :source_url, :captured_at, :fresh_until, :corpus]))
    |> canonical_hash()
  end

  defp content_hash(body, attrs) do
    %{
      body: body,
      claims: field(attrs, :claims) || %{},
      evidence_refs: field(attrs, :evidence_refs) || [],
      source_urls: field(attrs, :source_urls) || [],
      target_url: field(attrs, :target_url),
      target_owner_profile_url: field(attrs, :target_owner_profile_url),
      target_intelligence_id: field(attrs, :target_intelligence_id),
      policy_version: field(attrs, :policy_version) || @policy_version
    }
    |> canonical_hash()
  end

  defp draft_attrs(draft) do
    %{
      claims: draft.claims,
      evidence_refs: draft.evidence_refs,
      source_urls: draft.source_urls,
      target_url: draft.target_url,
      target_owner_profile_url: draft.target_owner_profile_url,
      target_intelligence_id: draft.target_intelligence_id,
      policy_version: draft.policy_version
    }
  end

  defp canonical_hash(value) do
    :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
    |> Base.encode16(case: :lower)
  end

  defp evidence_supports_sentence?(sentence, corpus) do
    evidence_words =
      corpus
      |> String.downcase()
      |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)
      |> MapSet.new()

    claim_words =
      sentence
      |> String.downcase()
      |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)
      |> Enum.reject(&(String.length(&1) < 4))
      |> MapSet.new()

    MapSet.size(claim_words) > 0 and MapSet.subset?(claim_words, evidence_words)
  end

  defp canonical_profile(nil), do: nil

  defp canonical_profile(url) when is_binary(url) do
    url
    |> String.trim()
    |> String.downcase()
    |> String.trim_trailing("/")
    |> String.replace(~r/^https?:\/\/(?:www\.)?/u, "")
  end

  defp field(map, key) when is_map(map), do: Map.get(map, key) || Map.get(map, to_string(key))
end
