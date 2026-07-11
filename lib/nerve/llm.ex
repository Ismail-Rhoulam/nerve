defmodule Nerve.LLM do
  @moduledoc """
  The LLM drafting seam — the one external software dependency (.docs/01). Two
  distinct pipelines, two contexts, two models:

    * `draft_comment/2` — passes ONLY the specific post's content. Routed to a
      cheap small model (.docs/06 cost discipline).
    * `draft_message/2` — passes the prospect's full assembled dossier. Routed to
      the expensive model.

  Both outputs are persisted as `pending` drafts by `Nerve.Outreach` and enter the
  human approval queue — nothing is ever posted or sent automatically. The provider
  is swappable behind this adapter behaviour.
  """
  use Boundary, deps: [Nerve], exports: []

  @callback draft_comment(post_content :: String.t(), opts :: keyword()) ::
              {:ok, String.t()} | {:error, term()}
  @callback draft_message(dossier :: map(), opts :: keyword()) ::
              {:ok, String.t()} | {:error, term()}
  @callback classify_fit(profile :: map(), targeting :: map()) ::
              {:ok, map()} | {:error, term()}
  @callback classify_handoff(reply :: String.t(), signals :: [map()]) ::
              {:ok, map()} | {:error, term()}

  @spec draft_comment(String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def draft_comment(post_content, opts \\ []), do: adapter().draft_comment(post_content, opts)

  @spec draft_message(map(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def draft_message(dossier, opts \\ []), do: adapter().draft_message(dossier, opts)

  @doc """
  Classifies a discovered PUBLIC profile against an ICP's targeting filters into the
  structured Fit features the scorer consumes (role_match, seniority, industry_match,
  geo_lang_match, …) — public data + LLM inference, never a paid enrichment provider.
  """
  @spec classify_fit(map(), map()) :: {:ok, map()} | {:error, term()}
  def classify_fit(profile, targeting), do: adapter().classify_fit(profile, targeting)

  @doc "Classifies an inbound reply against tenant-configured handoff signals."
  def classify_handoff(reply, signals), do: adapter().classify_handoff(reply, signals)

  defp adapter, do: Application.fetch_env!(:nerve, __MODULE__)[:adapter]
end
