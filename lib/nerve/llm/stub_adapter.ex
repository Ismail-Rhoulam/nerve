defmodule Nerve.LLM.StubAdapter do
  @moduledoc """
  Deterministic LLM adapter for dev/test. Produces a plausible, clearly-marked
  draft without any external call, so the operator surface and tests work offline.
  """
  @behaviour Nerve.LLM

  @impl true
  def draft_comment(post_content, _opts) do
    snippet = post_content |> String.slice(0, 60) |> String.trim()
    {:ok, "Great point on \"#{snippet}…\" — curious how you're approaching the trade-offs here?"}
  end

  @impl true
  def draft_message(%{message_kind: "followup"} = dossier, _opts) do
    name = dossier[:first_name] || "there"
    hook = dossier[:interaction_hook] || "your recent post"

    {:ok,
     "Hi #{name} - following up once more on #{hook} (note #{dossier.followup_number}). Would a brief exchange be useful?"}
  end

  def draft_message(dossier, _opts) do
    name = dossier[:first_name] || dossier["first_name"] || "there"
    hook = dossier[:interaction_hook] || dossier["interaction_hook"] || "your recent post"

    {:ok,
     "Hi #{name} — really enjoyed #{hook}. Given what you're building, thought it might be worth comparing notes. Open to a quick chat?"}
  end

  @impl true
  def classify_fit(profile, targeting) do
    title = str(profile["title"] || profile[:title])
    titles = (targeting["titles"] || targeting[:titles] || []) |> Enum.map(&String.downcase/1)

    role_match =
      if titles == [] or Enum.any?(titles, &String.contains?(title, &1)), do: 1, else: 0

    # Discovered via a live signal → the prospect is active by definition.
    {:ok,
     %{
       "role_match" => role_match,
       "company_size_in_band" => 1,
       "industry_match" => 1,
       "geo_lang_match" => 1,
       "seniority" => seniority(title),
       "activity_level" => 1,
       "intent_signals" => 0.5
     }}
  end

  @impl true
  def classify_handoff(reply, signals) do
    normalized = String.downcase(reply)

    match =
      Enum.find(signals, fn signal ->
        examples = signal[:examples] || signal["examples"] || []
        Enum.any?(examples, &String.contains?(normalized, String.downcase(&1)))
      end)

    if match do
      {:ok,
       %{
         "matched_signal_id" => match[:id] || match["id"],
         "confidence" => 0.95,
         "evidence" => "semantic example match"
       }}
    else
      {:ok,
       %{
         "matched_signal_id" => nil,
         "confidence" => 0.0,
         "evidence" => "no configured signal matched"
       }}
    end
  end

  defp seniority(title) do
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

  defp str(nil), do: ""
  defp str(s), do: String.downcase(to_string(s))
end
