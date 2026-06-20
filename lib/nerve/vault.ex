defmodule Nerve.Vault do
  @moduledoc """
  Cloak vault for Plane A PII encryption at rest (.docs/03). The key comes from
  `NERVE_CLOAK_KEY` (base64 of 32 bytes) via runtime config — never compiled in.
  Started early in the supervision tree so schemas can encrypt/decrypt at runtime.
  """
  use Cloak.Vault, otp_app: :nerve

  @impl GenServer
  def init(config) do
    key =
      Application.fetch_env!(:nerve, Nerve.Crypto)[:cloak_key]
      |> Base.decode64!()

    config =
      Keyword.put(config, :ciphers,
        default: {Cloak.Ciphers.AES.GCM, tag: "AES.GCM.V1", key: key, iv_length: 12}
      )

    {:ok, config}
  end
end
