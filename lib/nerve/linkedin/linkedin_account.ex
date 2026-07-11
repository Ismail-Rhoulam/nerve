defmodule Nerve.LinkedIn.LinkedInAccount do
  @moduledoc "A tenant-owned LinkedIn identity and its isolated safety state."
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(active paused disconnected)
  @health_statuses ~w(unknown healthy unhealthy challenged restricted)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "linkedin_accounts" do
    field :tenant_id, :binary_id
    field :name, :string
    field :profile_url, Nerve.EncryptedBinary, redact: true
    field :session_state, Nerve.EncryptedBinary, redact: true
    field :proxy_url, Nerve.EncryptedBinary, redact: true
    field :timezone, :string, default: "Etc/UTC"
    field :status, :string, default: "paused"
    field :health_status, :string, default: "unknown"
    field :warmup_started_on, :date
    field :pause_reason, :string
    field :paused_at, :utc_datetime_usec
    field :last_health_checked_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(account, attrs) do
    account
    |> cast(attrs, [
      :tenant_id,
      :name,
      :profile_url,
      :session_state,
      :proxy_url,
      :timezone,
      :status,
      :health_status,
      :warmup_started_on,
      :pause_reason,
      :paused_at,
      :last_health_checked_at
    ])
    |> validate_required([:tenant_id, :name, :timezone])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:health_status, @health_statuses)
    |> validate_timezone()
    |> validate_active_readiness()
  end

  defp validate_timezone(changeset) do
    validate_change(changeset, :timezone, fn :timezone, timezone ->
      case DateTime.now(timezone, Tz.TimeZoneDatabase) do
        {:ok, _} -> []
        _ -> [timezone: "is not a valid IANA timezone"]
      end
    end)
  end

  defp validate_active_readiness(changeset) do
    if get_field(changeset, :status) == "active" do
      changeset
      |> require_present(:session_state, "is required before activation")
      |> require_present(:proxy_url, "is required before activation")
      |> require_healthy()
    else
      changeset
    end
  end

  defp require_present(changeset, field, message) do
    if get_field(changeset, field) in [nil, ""],
      do: add_error(changeset, field, message),
      else: changeset
  end

  defp require_healthy(changeset) do
    if get_field(changeset, :health_status) == "healthy",
      do: changeset,
      else: add_error(changeset, :health_status, "must be healthy before activation")
  end
end
