defmodule Nerve.Crypto do
  @moduledoc """
  The keyed-HMAC reference functions that make cross-tenant linkage
  cryptographically impossible (.docs/03), plus URL normalization so a prospect's
  ref is stable.

  Two distinct keys, two distinct purposes:

    * `prospect_ref/2` — HMAC-SHA256(**tenant_secret**, linkedin_url). Per-tenant
      key: the same person in two tenants yields two *unlinkable* refs. This is the
      ONLY identifier that crosses Plane A → Plane B. Tenant-secret rotation is the
      right-to-erasure lever (rotate + delete the Plane A row → orphaned refs).

    * `tenant_ref/1` — HMAC-SHA256(**global key**, tenant_id). One global key:
      segments Plane B by tenant without identifying which tenant.

  Both are deterministic and one-way. Raw tenant_id / linkedin_url never appear in
  Plane B — only these refs do.
  """

  @doc "Per-tenant prospect reference (the only id that crosses into Plane B)."
  @spec prospect_ref(binary(), String.t()) :: String.t()
  def prospect_ref(tenant_secret, linkedin_url)
      when is_binary(tenant_secret) and is_binary(linkedin_url) do
    hmac(tenant_secret, normalize_linkedin_url(linkedin_url))
  end

  @doc "Global tenant reference (segments Plane B without identifying the tenant)."
  @spec tenant_ref(String.t()) :: String.t()
  def tenant_ref(tenant_id) when is_binary(tenant_id) do
    hmac(global_key(), tenant_id)
  end

  @doc """
  Global campaign reference: segments Plane B events by campaign WITHOUT writing the
  live Plane A `campaigns.id` into the Learning Plane. Domain-separated (`campaign:`
  prefix) so it can never collide with a `tenant_ref`. One-way — a Plane B reader
  cannot join back to a specific Plane A campaign without the global key.
  """
  @spec campaign_ref(String.t()) :: String.t()
  def campaign_ref(campaign_id) when is_binary(campaign_id) do
    hmac(global_key(), "campaign:" <> campaign_id)
  end

  @doc "Generates a fresh, high-entropy per-tenant secret for HMAC keying."
  @spec generate_tenant_secret() :: binary()
  def generate_tenant_secret do
    :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
  end

  @doc """
  Canonicalizes a LinkedIn profile URL so the same profile always hashes equally:
  lowercase host+path, drop scheme/query/fragment, strip a trailing slash.
  """
  @spec normalize_linkedin_url(String.t()) :: String.t()
  def normalize_linkedin_url(url) when is_binary(url) do
    uri = URI.parse(String.trim(url))
    host = (uri.host || "") |> String.downcase() |> String.replace_prefix("www.", "")
    path = (uri.path || "") |> String.downcase() |> String.trim_trailing("/")
    host <> path
  end

  defp hmac(key, data) do
    :crypto.mac(:hmac, :sha256, key, data) |> Base.url_encode64(padding: false)
  end

  defp global_key do
    Application.fetch_env!(:nerve, __MODULE__)[:global_tenant_key] ||
      raise "Nerve.Crypto global_tenant_key is not configured"
  end
end
