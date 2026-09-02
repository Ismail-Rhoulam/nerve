defmodule Nerve.LinkedIn do
  @moduledoc "Tenant-scoped LinkedIn accounts and account-level safety state."
  use Boundary,
    deps: [Nerve, Nerve.Repo, Nerve.Tenancy, Nerve.Notifications],
    exports: [LinkedInAccount, ProxyAssignment, ProxyAssignmentHistory, ProxyControl]

  import Ecto.Query
  alias Nerve.LinkedIn.{LinkedInAccount, ProxyAssignment, ProxyControl, SessionClient}
  alias Nerve.{Notifications, Repo, Tenancy}
  alias Nerve.Tenancy.Tenant

  @connection_fields ~w(profile_url session_state timezone locale)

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

      with {:ok, updated} <- current |> LinkedInAccount.changeset(attrs) |> Repo.update() do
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

  def available_proxy_providers, do: ProxyControl.available_providers()

  def provision_proxy(%Tenant{} = tenant, linkedin_account_id, provider_ref),
    do: ProxyControl.provision(tenant, linkedin_account_id, provider_ref)

  def proxy_endpoint(%Tenant{} = tenant, linkedin_account_id),
    do: ProxyControl.endpoint_for(tenant, linkedin_account_id)

  def connection_snapshot(%Tenant{} = tenant, %LinkedInAccount{} = expected) do
    with_locked_connection(tenant, expected.id, fn current, assignment ->
      case dispatch_connection_status(current, assignment, expected.connection_version) do
        :ok -> {:ok, %{account: current, assignment: assignment}}
        {:error, reason} -> {:error, reason}
      end
    end)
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
         :ok <- verified_connection_version(account, assignment) do
      matching_timezone(account, assignment)
    end
  end

  defp matching_connection_version(%{connection_version: version}, version), do: :ok
  defp matching_connection_version(_account, _version), do: {:error, :connection_version_changed}

  defp active_account(%{status: "active", health_status: "healthy"}), do: :ok
  defp active_account(_account), do: {:error, :linkedin_account_unavailable}

  defp matching_assignment(_account, nil), do: {:error, :proxy_verification_missing}

  defp matching_assignment(_account, assignment) do
    if assignment.status == "active" and is_binary(assignment.provider_ref),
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

  def pause_account(%Tenant{} = tenant, %LinkedInAccount{} = account, reason) do
    result =
      update_account(tenant, account, %{
        status: "paused",
        pause_reason: reason,
        paused_at: DateTime.utc_now()
      })

    maybe_alert_account_pause(tenant, account, reason, result)
    result
  end

  def require_reauth(
        %Tenant{} = tenant,
        %LinkedInAccount{} = account,
        reason \\ "reauth_required"
      ) do
    result =
      update_account(tenant, account, %{
        status: "paused",
        health_status: "unhealthy",
        pause_reason: reason,
        paused_at: DateTime.utc_now(),
        last_health_checked_at: DateTime.utc_now()
      })

    maybe_alert_account_pause(tenant, account, reason, result)
    result
  end

  defp maybe_alert_account_pause(tenant, account, reason, {:ok, updated}) do
    if safety_pause_reason?(reason) do
      Notifications.alert(
        tenant,
        "linkedin_account_paused",
        %{
          account_id: account.id,
          reason: to_string(reason),
          connection_version: updated.connection_version
        },
        "linkedin-account:#{account.id}:#{updated.connection_version}:#{reason}"
      )
    end
  end

  defp maybe_alert_account_pause(_tenant, _account, _reason, _result), do: :ok

  defp safety_pause_reason?(reason) do
    reason = to_string(reason)

    String.contains?(reason, [
      "challenge",
      "restricted",
      "reauth",
      "session",
      "proxy",
      "outcome_unknown",
      "invalid_worker_response"
    ])
  end

  def validate_account(%Tenant{} = tenant, %LinkedInAccount{} = account) do
    with_locked_connection(tenant, account.id, fn current, assignment ->
      case validate_connection_material(current, assignment) do
        :ok -> validate_browser_session(tenant, current, assignment)
        {:error, reason} -> fail_validation(tenant, current, reason)
      end
    end)
  end

  @doc """
  Performs the real proxy/session acceptance check repeatedly for at least two
  accounts. The returned evidence contains only hashes, never proxy credentials,
  session state, profile URLs, or raw egress IPs.
  """
  def verify_pilot_egress(%Tenant{} = tenant, account_ids, rounds \\ 2)
      when is_list(account_ids) and is_integer(rounds) do
    account_ids = Enum.uniq(account_ids)

    cond do
      length(account_ids) < 2 ->
        {:error, :at_least_two_accounts_required}

      rounds < 2 ->
        {:error, :at_least_two_rounds_required}

      true ->
        with {:ok, samples} <- collect_pilot_samples(tenant, account_ids, rounds),
             :ok <- stable_pilot_samples(samples),
             :ok <- distinct_pilot_egress(samples, account_ids) do
          {:ok,
           %{
             rounds: rounds,
             accounts:
               Enum.map(account_ids, fn account_id ->
                 account_samples = Map.fetch!(samples, account_id)
                 first = hd(account_samples)

                 %{
                   account_ref: safe_ref(account_id),
                   egress_ref: safe_ref(first.egress_ip),
                   fingerprint_ref: safe_ref(first.fingerprint),
                   verified_connection_version: first.connection_version
                 }
               end)
           }}
        end
    end
  end

  defp collect_pilot_samples(tenant, account_ids, rounds) do
    Enum.reduce_while(1..rounds, {:ok, %{}}, fn _round, {:ok, samples} ->
      Enum.reduce_while(account_ids, {:ok, samples}, fn account_id, {:ok, acc} ->
        account = get_account!(tenant, account_id)

        case validate_account(tenant, account) do
          {:ok, %{status: "active", health_status: "healthy"} = validated} ->
            assignment = proxy_assignment(tenant, validated)

            if complete_pilot_sample?(assignment) do
              sample = %{
                egress_ip: assignment.verified_egress_ip,
                fingerprint: assignment.verified_fingerprint,
                connection_version: assignment.verified_connection_version
              }

              {:cont, {:ok, Map.update(acc, account_id, [sample], &[sample | &1])}}
            else
              {:halt, {:error, {:incomplete_proxy_evidence, safe_ref(account_id)}}}
            end

          {:ok, _paused} ->
            {:halt, {:error, {:account_validation_failed, safe_ref(account_id)}}}

          {:error, reason} ->
            {:halt, {:error, {:account_validation_failed, safe_ref(account_id), reason}}}
        end
      end)
      |> case do
        {:ok, updated} -> {:cont, {:ok, updated}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp stable_pilot_samples(samples) do
    stable? =
      Enum.all?(samples, fn {_account_id, account_samples} ->
        account_samples
        |> Enum.map(&{&1.egress_ip, &1.fingerprint, &1.connection_version})
        |> Enum.uniq()
        |> length() == 1
      end)

    if stable?, do: :ok, else: {:error, :proxy_route_not_stable}
  end

  defp distinct_pilot_egress(samples, account_ids) do
    distinct_count =
      samples
      |> Enum.map(fn {_account_id, account_samples} -> hd(account_samples).egress_ip end)
      |> Enum.uniq()
      |> length()

    if distinct_count == length(account_ids),
      do: :ok,
      else: {:error, :proxy_egress_not_dedicated}
  end

  defp complete_pilot_sample?(assignment) do
    assignment && assignment.status == "active" &&
      is_binary(assignment.verified_egress_ip) &&
      is_binary(assignment.verified_fingerprint) &&
      is_integer(assignment.verified_connection_version)
  end

  defp safe_ref(value) do
    :crypto.hash(:sha256, value)
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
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

  def refresh_verified_connection(
        %Tenant{} = tenant,
        %LinkedInAccount{} = account,
        storage_state,
        evidence
      )
      when is_map(storage_state) and is_map(evidence) do
    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)

      current =
        Repo.one!(from(a in LinkedInAccount, where: a.id == ^account.id, lock: "FOR UPDATE"))

      assignment =
        Repo.one!(
          from(p in ProxyAssignment,
            where: p.linkedin_account_id == ^account.id,
            lock: "FOR UPDATE"
          )
        )

      with :ok <- verified_worker_evidence(current, assignment, evidence),
           {:ok, _assignment} <-
             assignment
             |> ProxyAssignment.changeset(%{
               verified_at: DateTime.utc_now(),
               request_count: assignment.request_count + 1,
               last_used_at: DateTime.utc_now()
             })
             |> Repo.update(),
           {:ok, updated} <-
             current
             |> LinkedInAccount.changeset(%{
               session_state: Jason.encode!(storage_state),
               last_health_checked_at: DateTime.utc_now()
             })
             |> Repo.update() do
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

  defp verified_worker_evidence(account, assignment, evidence) do
    cond do
      evidence["connection_version"] != account.connection_version ->
        {:error, :stale_worker_connection_version}

      evidence["egress_ip"] != assignment.verified_egress_ip ->
        {:error, :proxy_egress_mismatch}

      evidence["proxy_fingerprint"] != assignment.verified_fingerprint ->
        {:error, :proxy_fingerprint_mismatch}

      evidence["egress_timezone"] != account.timezone ->
        {:error, :proxy_timezone_mismatch}

      true ->
        :ok
    end
  end

  defp validate_connection_material(account, assignment) do
    cond do
      blank?(account.session_state) -> {:error, :session_state_missing}
      blank?(account.profile_url) -> {:error, :profile_url_missing}
      is_nil(assignment) -> {:error, :proxy_assignment_missing}
      assignment.status != "active" -> {:error, :proxy_assignment_inactive}
      blank?(assignment.provider_ref) -> {:error, :proxy_provider_missing}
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
