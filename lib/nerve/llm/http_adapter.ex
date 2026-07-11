defmodule Nerve.LLM.HTTPAdapter do
  @moduledoc """
  Production LLM adapter — calls the external Messages API. Comment drafting uses
  the cheap model (post-only context); message drafting uses the expensive model
  (full dossier). Provider config lives in runtime.exs; the API key is never logged.
  """
  @behaviour Nerve.LLM

  @comment_system """
  You draft a single short, specific LinkedIn comment on the post below. Be warm,
  non-salesy, add a genuine point or question. One or two sentences. No emojis, no
  hashtags, no pitch. Output only the comment text.
  """

  @message_system """
  You draft one short, personalized LinkedIn message to a prospect using the
  dossier below. Reference the SPECIFIC interaction that earned the outreach. Warm,
  concise, no hard pitch, end with a low-friction ask. Output only the message text.
  """

  @impl true
  def draft_comment(post_content, opts) do
    call(config()[:comment_model], @comment_system, "Post:\n#{post_content}", opts)
  end

  @impl true
  def draft_message(dossier, opts) do
    call(config()[:message_model], @message_system, "Dossier:\n#{Jason.encode!(dossier)}", opts)
  end

  @classify_system """
  You classify a LinkedIn PUBLIC profile against an Ideal Customer Profile. Output
  ONLY a JSON object with these keys, no prose:
    role_match (0..1), company_size_in_band (0 or 1), industry_match (0 or 1),
    geo_lang_match (0 or 1), seniority ("c_level"|"vp"|"director"|"manager"|"ic"),
    activity_level (0..1), intent_signals (0..1), hard_filter_excluded (true|false).
  Infer from public data only; when unsure use conservative values.
  """

  @impl true
  def classify_fit(profile, targeting) do
    user = "ICP targeting:\n#{Jason.encode!(targeting)}\n\nProfile:\n#{Jason.encode!(profile)}"

    with {:ok, text} <- call(config()[:comment_model], @classify_system, user, max_tokens: 300),
         {:ok, map} <- decode_json(text) do
      {:ok, map}
    end
  end

  @handoff_system """
  Classify one inbound LinkedIn reply against tenant-configured handoff signals.
  Return ONLY JSON with matched_signal_id (string or null), confidence (0..1),
  and a short evidence explanation. Never invent a signal outside the supplied list.
  """

  @impl true
  def classify_handoff(reply, signals) do
    user = "Signals:\n#{Jason.encode!(signals)}\n\nInbound reply:\n#{reply}"

    with {:ok, text} <- call(config()[:message_model], @handoff_system, user, max_tokens: 240),
         {:ok, map} <- decode_json(text) do
      {:ok, map}
    end
  end

  defp decode_json(text) do
    # Be tolerant of a model that wraps JSON in prose/fences: grab the first object.
    case Regex.run(~r/\{.*\}/s, text) do
      [json] ->
        case Jason.decode(json) do
          {:ok, map} when is_map(map) -> {:ok, map}
          _ -> {:error, :bad_classification}
        end

      _ ->
        {:error, :bad_classification}
    end
  end

  defp call(model, system, user, opts) do
    cfg = config()

    body = %{
      model: model,
      max_tokens: Keyword.get(opts, :max_tokens, 320),
      system: system,
      messages: [%{role: "user", content: user}]
    }

    req =
      Req.new(
        base_url: cfg[:api_base],
        headers: [
          {"x-api-key", cfg[:api_key]},
          {"anthropic-version", "2023-06-01"}
        ],
        receive_timeout: 30_000,
        retry: :transient
      )

    case Req.post(req, url: "/v1/messages", json: body) do
      {:ok, %Req.Response{status: 200, body: %{"content" => [%{"text" => text} | _]}}} ->
        {:ok, String.trim(text)}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:llm_http, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp config, do: Application.fetch_env!(:nerve, Nerve.LLM)
end
