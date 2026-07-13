defmodule Nerve.LinkedIn do
  @moduledoc "Tenant-scoped LinkedIn accounts and account-level safety state."
  use Boundary,
    deps: [Nerve, Nerve.Repo, Nerve.Tenancy],
    exports: [LinkedInAccount, ProxyAssignment]

  import Ecto.Query
  alias Nerve.LinkedIn.{LinkedInAccount, ProxyAssignment, SessionClient}
  alias Nerve.{Repo, Tenancy}
  alias Nerve.Tenancy.Tenant

  @connection_fields ~w(profile_url session_state proxy_url timezone locale)
  @proxy_verification_max_age_seconds 15 * 60

  def create_account(%Tenant{} = tenant, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      %LinkedInAccount{}
      |> LinkedInAccount.changeset(stringify(attrs) |> Map.put("tenant_id", tenant.id))
      |> Repo.insert()
    end)
  end

  def update_account(%Tenant{} = tenant, %LinkedInAccount{} = account, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      account |> LinkedInAccount.changeset(stringify(attrs)) |> Repo.update()
    end)
  end

  def update_connection(%Tenant{} = tenant, %LinkedInAccount{} = account, attrs) do
    attrs = stringify(attrs)

    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)

      current =
        Repo.one!(from(a in LinkedInAccount, where: a.id == ^account.id, lock: "FOR UPDATE"))

      changed? = Enum.any?(@connection_fields, &materially_changed?(current, attrs, &1))

      attrs =
        if changed? do
          Map.merge(attrs, %{
            "connection_version" => current.connection_version + 1,
            "status" => "paused",
            "health_status" => "unknown",
            "pause_reason" => "connection_material_changed",
            "paused_at" => DateTime.utc_now()
          })
        else
          attrs
        end

      with {:ok, updated} <- current |> LinkedInAccount.changeset(attrs) |> Repo.update(),
           {:ok, _assignment} <- sync_proxy_assignment(tenant, updated, attrs, changed?) do
        updated
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, updated} -> {:ok, updated}
      {:error, reason} -> {:error, reason}
    end
  end

  def get_account!(%Tenant{} = tenant, id),
    do: Tenancy.with_tenant(tenant, fn -> Repo.get!(LinkedInAccount, id) end)

  def list_accounts(%Tenant{} = tenant) do
    Tenancy.with_tenant(tenant, fn ->
      Repo.all(from account in LinkedInAccount, order_by: account.name)
    end)
  end

  def proxy_assignment(%Tenant{} = tenant, %LinkedInAccount{} = account) do
    Tenancy.with_tenant(tenant, fn -> Repo.get(ProxyAssignment, account.id) end)
  end

  @doc "Runs an account operation while its account and proxy rows are locked."
  def with_locked_connection(%Tenant{} = tenant, account_id, fun) when is_function(fun, 2) do
    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)

      account =
        Repo.one(from(a in LinkedInAccount, where: a.id == ^account_id, lock: "FOR UPDATE"))

      case account do
        nil ->
          {:error, :linkedin_account_not_found}

        account ->
          assignment =
            Repo.one(
              from(p in ProxyAssignment,
                where: p.linkedin_account_id == ^account.id,
                lock: "FOR UPDATE"
              )
            )

          fun.(account, assignment)
      end
    end)
    |> case do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  def dispatch_connection_status(account, assignment, expected_version) do
    with :ok <- matching_connection_version(account, expected_version),
         :ok <- active_account(account),
         :ok <- matching_assignment(account, assignment),
         :ok <- complete_verification(assignment),
         :ok <- verified_connection_version(account, assignment),
         :ok <- matching_timezone(account, assignment) do
      fresh_verification(assignment)
    end
  end

  defp matching_connection_version(%{connection_version: version}, version), do: :ok
  defp matching_connection_version(_account, _version), do: {:error, :connection_version_changed}

  defp active_account(%{status: "active", health_status: "healthy"}), do: :ok
  defp active_account(_account), do: {:error, :linkedin_account_unavailable}

  defp matching_assignment(_account, nil), do: {:error, :proxy_verification_missing}

  defp matching_assignment(account, assignment) do
    if assignment.status == "active" and assignment.proxy_url == account.proxy_url,
      do: :ok,
      else: {:error, :proxy_assignment_mismatch}
  end

  defp complete_verification(assignment) do
    if assignment.verified_at && assignment.verified_egress_ip &&
         assignment.verified_fingerprint,
       do: :ok,
       else: {:error, :proxy_verification_missing}
  end

  defp verified_connection_version(account, assignment) do
    if assignment.verified_connection_version == account.connection_version,
      do: :ok,
      else: {:error, :connection_version_unverified}
  end

  defp matching_timezone(account, assignment) do
    if assignment.verified_timezone == account.timezone,
      do: :ok,
      else: {:error, :proxy_timezone_mismatch}
  end

  defp fresh_verification(assignment) do
    if verification_stale?(assignment.verified_at, DateTime.utc_now()),
      do: {:error, :proxy_verification_stale},
      else: :ok
  end

  def pause_account(%Tenant{} = tenant, %LinkedInAccount{} = account, reason) do
    update_account(tenant, account, %{
      status: "paused",
      pause_reason: reason,
      paused_at: DateTime.utc_now()
    })
  end

  def require_reauth(
        %Tenant{} = tenant,
        %LinkedInAccount{} = account,
        reason \\ "reauth_required"
      ) do
    update_account(tenant, account, %{
      status: "paused",
      health_status: "unhealthy",
      pause_reason: reason,
      paused_at: DateTime.utc_now(),
      last_health_checked_at: DateTime.utc_now()
    })
  end

  def validate_account(%Tenant{} = tenant, %LinkedInAccount{} = account) do
    with_locked_connection(tenant, account.id, fn current, assignment ->
      case validate_connection_material(current, assignment) do
        :ok -> validate_browser_session(tenant, current, assignment)
        {:error, reason} -> fail_validation(tenant, current, reason)
      end
    end)
  end

  defp verification_stale?(verified_at, now) do
    age = DateTime.diff(now, verified_at, :second)
    age < -60 or age > proxy_verification_max_age_seconds()
  end

  defp proxy_verification_max_age_seconds do
    Application.get_env(:nerve, __MODULE__, [])
    |> Keyword.get(:proxy_verification_max_age_seconds, @proxy_verification_max_age_seconds)
  end

  defp validate_browser_session(tenant, account, assignment) do
    with {:ok, result} <- SessionClient.validate(account, assignment),
         :ok <- verify_profile_result(account, result),
         {:ok, updated} <- persist_validated_connection(tenant, account, assignment, result) do
      {:ok, updated}
    else
      {:error, reason} ->
        update_account(tenant, account, %{
          status: "paused",
          health_status: health_from(reason),
          pause_reason: validation_reason(reason),
          paused_at: DateTime.utc_now(),
          last_health_checked_at: DateTime.utc_now()
        })
    end
  end

  def persist_refreshed_session(
        %Tenant{} = tenant,
        %LinkedInAccount{} = account,
        storage_state
      )
      when is_map(storage_state) do
    update_account(tenant, account, %{session_state: Jason.encode!(storage_state)})
  end

  defp validate_connection_material(account, assignment) do
    cond do
      blank?(account.session_state) -> {:error, :session_state_missing}
      blank?(account.proxy_url) -> {:error, :proxy_missing}
      blank?(account.profile_url) -> {:error, :profile_url_missing}
      is_nil(assignment) -> {:error, :proxy_assignment_missing}
      assignment.status != "active" -> {:error, :proxy_assignment_inactive}
      assignment.proxy_url != account.proxy_url -> {:error, :proxy_assignment_mismatch}
      true -> :ok
    end
  end

  defp persist_validated_connection(_tenant, account, assignment, result) do
    now = DateTime.utc_now()

    assignment_attrs = %{
      verified_egress_ip: result["egress_ip"],
      verified_fingerprint: result["proxy_fingerprint"],
      verified_timezone: result["egress_timezone"],
      verified_country: result["egress_country"],
      verified_at: now,
      verified_connection_version: account.connection_version,
      status: "active"
    }

    account_attrs = %{
      status: "active",
      health_status: "healthy",
      session_state: Jason.encode!(result["storage_state"]),
      pause_reason: nil,
      paused_at: nil,
      last_health_checked_at: now,
      warmup_started_on: account.warmup_started_on || Date.utc_today()
    }

    case assignment
         |> ProxyAssignment.changeset(assignment_attrs)
         |> Repo.update(mode: :savepoint) do
      {:ok, _assignment} ->
        account |> LinkedInAccount.changeset(account_attrs) |> Repo.update()

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp sync_proxy_assignment(tenant, account, attrs, changed?) do
    case {Repo.get(ProxyAssignment, account.id), attrs["proxy_url"] || account.proxy_url} do
      {nil, nil} ->
        {:ok, nil}

      {assignment, proxy_url} ->
        assignment = assignment || %ProxyAssignment{linkedin_account_id: account.id}

        verification_attrs =
          if changed?,
            do: %{
              verified_egress_ip: nil,
              verified_fingerprint: nil,
              verified_timezone: nil,
              verified_country: nil,
              verified_at: nil,
              verified_connection_version: nil
            },
            else: %{}

        assignment
        |> ProxyAssignment.changeset(
          Map.merge(verification_attrs, %{
            tenant_id: tenant.id,
            linkedin_account_id: account.id,
            proxy_url: proxy_url,
            status: "active"
          })
        )
        |> Repo.insert_or_update()
    end
  end

  defp fail_validation(tenant, account, reason) do
    update_account(tenant, account, %{
      status: "paused",
      health_status: "unknown",
      pause_reason: Atom.to_string(reason),
      paused_at: DateTime.utc_now(),
      last_health_checked_at: DateTime.utc_now()
    })
  end

  defp health_from({:session_validation_failed, _reason, "challenged"}), do: "challenged"
  defp health_from({:session_validation_failed, _reason, "restricted"}), do: "restricted"
  defp health_from(_), do: "unhealthy"

  defp validation_reason({:session_validation_failed, reason, _health}), do: reason
  defp validation_reason(%Ecto.Changeset{}), do: "connection_verification_persistence_failed"
  defp validation_reason(reason), do: inspect(reason)

  defp verify_profile_result(account, %{
         "profile_identifier" => identifier,
         "authenticated_profile_url" => authenticated
       }) do
    expected = canonical_profile_identifier(account.profile_url)
    actual = canonical_profile_identifier(authenticated)

    if expected == identifier and expected == actual,
      do: :ok,
      else: {:error, :linkedin_identity_mismatch}
  end

  defp verify_profile_result(_account, _result), do: {:error, :invalid_validation_response}

  defp canonical_profile_identifier(value) do
    value
    |> URI.parse()
    |> Map.get(:path)
    |> to_string()
    |> String.split("/", trim: true)
    |> case do
      ["in", identifier] -> String.downcase(identifier)
      _ -> nil
    end
  end

  defp materially_changed?(account, attrs, field) do
    case Map.fetch(attrs, field) do
      {:ok, value} -> value != Map.get(account, String.to_existing_atom(field))
      :error -> false
    end
  end

  defp blank?(value), do: value in [nil, ""]

  defp stringify(map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)
end
