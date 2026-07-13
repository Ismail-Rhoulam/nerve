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
    changed? = Enum.any?(@connection_fields, &materially_changed?(account, attrs, &1))

    attrs =
      if changed? do
        Map.merge(attrs, %{
          "status" => "paused",
          "health_status" => "unknown",
          "pause_reason" => "connection_material_changed",
          "paused_at" => DateTime.utc_now()
        })
      else
        attrs
      end

    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)

      with {:ok, updated} <- account |> LinkedInAccount.changeset(attrs) |> Repo.update(),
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
    assignment = proxy_assignment(tenant, account)

    case validate_connection_material(account, assignment) do
      :ok -> validate_browser_session(tenant, account, assignment)
      {:error, reason} -> fail_validation(tenant, account, reason)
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

  defp persist_validated_connection(tenant, account, assignment, result) do
    Repo.transaction(fn ->
      Repo.set_tenant!(tenant.id)
      now = DateTime.utc_now()

      assignment_attrs = %{
        verified_egress_ip: result["egress_ip"],
        verified_fingerprint: result["proxy_fingerprint"],
        verified_timezone: result["egress_timezone"],
        verified_country: result["egress_country"],
        verified_at: now,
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

      with {:ok, _} <- assignment |> ProxyAssignment.changeset(assignment_attrs) |> Repo.update(),
           {:ok, updated} <- account |> LinkedInAccount.changeset(account_attrs) |> Repo.update() do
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
              verified_at: nil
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
