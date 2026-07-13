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
    field :locale, :string, default: "en-US"
    field :connection_version, :integer, default: 1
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
      :locale,
      :connection_version,
      :status,
      :health_status,
      :warmup_started_on,
      :pause_reason,
      :paused_at,
      :last_health_checked_at
    ])
    |> validate_required([:tenant_id, :name, :timezone, :locale])
    |> validate_length(:name, max: 200)
    |> validate_length(:profile_url, max: 500)
    |> validate_length(:proxy_url, max: 2048)
    |> validate_length(:session_state, max: 500_000)
    |> validate_length(:locale, min: 2, max: 35)
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:health_status, @health_statuses)
    |> validate_timezone()
    |> validate_profile_url()
    |> validate_proxy_url()
    |> validate_session_state()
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
      |> require_present(:profile_url, "is required before activation")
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

  defp validate_profile_url(changeset) do
    validate_change(changeset, :profile_url, fn :profile_url, value ->
      case URI.parse(value) do
        %URI{scheme: "https", host: host, path: path}
        when host in ["linkedin.com", "www.linkedin.com"] ->
          validate_profile_path(path)

        _ ->
          [profile_url: "must be a canonical HTTPS LinkedIn profile URL"]
      end
    end)
  end

  defp validate_profile_path(path) do
    if Regex.match?(~r{^/in/[^/?#]+/?$}, path || ""),
      do: [],
      else: [profile_url: "must be a canonical LinkedIn profile URL"]
  end

  defp validate_proxy_url(changeset) do
    validate_change(changeset, :proxy_url, fn :proxy_url, value ->
      case URI.parse(value) do
        %URI{scheme: scheme, host: host, port: port}
        when scheme in ["http", "https", "socks5"] and is_binary(host) and host != "" and
               is_integer(port) and port > 0 and port < 65_536 ->
          if explicit_proxy_port?(value),
            do: [],
            else: [proxy_url: "must include an explicit port"]

        _ ->
          [proxy_url: "must contain a supported scheme, host, and valid port"]
      end
    end)
  end

  defp explicit_proxy_port?(value) do
    authority =
      value
      |> String.split("://", parts: 2)
      |> List.last()
      |> String.split(~r{[/?#]}, parts: 2)
      |> List.first()
      |> String.split("@")
      |> List.last()

    Regex.match?(~r/^\[[^\]]+\]:\d+$/, authority) or Regex.match?(~r/:\d+$/, authority)
  end

  defp validate_session_state(changeset) do
    validate_change(changeset, :session_state, fn :session_state, value ->
      with {:ok, %{"cookies" => cookies, "origins" => origins}} <- Jason.decode(value),
           true <- is_list(cookies) and is_list(origins),
           true <- length(cookies) <= 5_000 and length(origins) <= 1_000,
           true <- Enum.all?(cookies, &is_map/1) and Enum.all?(origins, &is_map/1) do
        []
      else
        _ -> [session_state: "must be a valid Playwright storageState JSON object"]
      end
    end)
  end
end
