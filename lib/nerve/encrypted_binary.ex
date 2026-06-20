defmodule Nerve.EncryptedBinary do
  @moduledoc "Ecto type for AES-GCM encrypted-at-rest PII columns (Plane A only)."
  use Cloak.Ecto.Binary, vault: Nerve.Vault
end
