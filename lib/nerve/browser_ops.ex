defmodule Nerve.BrowserOps do
  @moduledoc "Account-scoped, idempotent dispatch of atomic LinkedIn browser actions."
  use Boundary,
    deps: [
      Nerve,
      Nerve.Repo,
      Nerve.Tenancy,
      Nerve.Events,
      Nerve.Prospects,
      Nerve.LinkedIn,
      Nerve.Campaigns,
      Nerve.ActionAttempts
    ],
    exports: [Client]

  alias Nerve.{ActionAttempts, Events, LinkedIn}
  alias Nerve.BrowserOps.Client
  alias Nerve.Campaigns.Campaign
  alias Nerve.LinkedIn.LinkedInAccount
  alias Nerve.Prospects.Prospect
  alias Nerve.Tenancy.Tenant

  @action_events %{
    "follow" => "followed",
    "like" => "post_liked",
    "comment" => "comment_posted",
    "connection_request" => "connection_sent",
    "message" => "message_sent"
  }

  @spec dispatch(
          Tenant.t(),
          LinkedInAccount.t(),
          Campaign.t(),
          Prospect.t(),
          atom() | String.t(),
          map(),
          keyword()
        ) ::
          {:ok, :done | :already_succeeded} | {:error, term()}
  def dispatch(tenant, account, campaign, prospect, action, params, opts \\ []) do
    action = to_string(action)
    key = Keyword.fetch!(opts, :idempotency_key)
    dry_run = Keyword.get(opts, :dry_run, false)

    LinkedIn.with_locked_connection(tenant, account.id, fn current, assignment ->
      with :ok <-
             LinkedIn.dispatch_connection_status(
               current,
               assignment,
               account.connection_version
             ),
           {:ok, attempt} <-
             create_or_reject_existing(tenant, current, campaign, action, key, params) do
        execute_attempt(
          tenant,
          current,
          assignment,
          prospect,
          action,
          attempt,
          %{key: key, params: params, dry_run: dry_run}
        )
      else
        {:already, :succeeded} -> {:ok, :already_succeeded}
        {:already, outcome} -> {:error, {:attempt_already_resolved, outcome}}
        {:error, :linkedin_account_unavailable} -> {:error, :linkedin_account_unavailable}
        {:error, :attempt_creation_failed} -> {:error, :attempt_creation_failed}
        {:error, reason} -> fail_closed_connection(tenant, current, reason)
      end
    end)
  end

  def emit_pool_telemetry do
    case Client.metrics() do
      {:ok, %{"queue_depth" => depth, "slot_utilization" => utilization}} ->
        :telemetry.execute(
          [:nerve, :browser_pool],
          %{queue_depth: depth, slot_utilization: utilization},
          %{}
        )

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  defp create_or_reject_existing(tenant, account, campaign, action, key, params) do
    attrs = %{
      linkedin_account_id: account.id,
      campaign_id: campaign.id,
      action_type: action,
      idempotency_key: key,
      request_params: redact_params(params)
    }

    case ActionAttempts.create_attempt(tenant, attrs) do
      {:ok, attempt} ->
        {:ok, attempt}

      {:error, %Ecto.Changeset{}} ->
        case ActionAttempts.fetch_by_key(tenant, account.id, key) do
          {:ok, attempt} -> {:already, String.to_atom(attempt.outcome)}
          :error -> {:error, :attempt_creation_failed}
        end
    end
  end

  defp execute_attempt(
         tenant,
         account,
         assignment,
         prospect,
         action,
         attempt,
         request
       ) do
    with {:ok, storage_state} <- Jason.decode(account.session_state),
         result <-
           Client.execute(%{
             action: action,
             user_id: account.id,
             linkedin_account_id: account.id,
             action_attempt_id: attempt.id,
             idempotency_key: request.key,
             params: stringify(request.params),
             proxy_url: account.proxy_url,
             storage_state: storage_state,
             locale: account.locale,
             timezone_id: account.timezone,
             connection_version: account.connection_version,
             expected_egress_ip: assignment.verified_egress_ip,
             expected_proxy_fingerprint: assignment.verified_fingerprint,
             dry_run: request.dry_run
           }) do
      case result do
        {:ok, response} ->
          resolve_response(tenant, account, prospect, action, attempt, response)

        {:error, {:transport, reason}} ->
          {:ok, _} =
            ActionAttempts.resolve(tenant, attempt, "outcome_unknown", %{
              error_reason: inspect(reason),
              external_evidence: %{"transport_response_missing" => true}
            })

          LinkedIn.pause_account(tenant, account, "action_outcome_unknown")
          {:error, {:outcome_unknown, attempt.id}}

        {:error, {:http, _status, _body} = reason} ->
          # An UNEXPECTED worker status (not 200/409/502/422) is ambiguous: the click
          # may have landed. Fail closed — record outcome_unknown and pause the account
          # rather than treat it as a safe failure that would be auto-retried into a
          # possible duplicate mutation.
          {:ok, _} =
            ActionAttempts.resolve(tenant, attempt, "outcome_unknown", %{
              error_reason: inspect(reason),
              external_evidence: %{"unexpected_worker_status" => true}
            })

          LinkedIn.pause_account(tenant, account, "action_outcome_unknown")
          {:error, {:outcome_unknown, attempt.id}}

        {:error, reason} ->
          {:ok, _} =
            ActionAttempts.resolve(tenant, attempt, "failed_safe", %{
              error_reason: inspect(reason)
            })

          {:error, reason}
      end
    else
      _ ->
        {:ok, _} =
          ActionAttempts.resolve(tenant, attempt, "failed_safe", %{
            error_reason: "invalid encrypted storageState"
          })

        LinkedIn.require_reauth(tenant, account, "invalid_session_state")
        {:error, {:reauth_required, "invalid_session_state"}}
    end
  end

  defp resolve_response(
         tenant,
         account,
         prospect,
         action,
         attempt,
         %{"outcome" => "succeeded", "storage_state" => storage_state} = body
       ) do
    {:ok, _} =
      ActionAttempts.resolve(tenant, attempt, "succeeded", %{
        external_evidence: body["external_evidence"] || %{}
      })

    case LinkedIn.persist_refreshed_session(tenant, account, storage_state) do
      {:ok, _account} -> :ok
      {:error, _reason} -> LinkedIn.pause_account(tenant, account, "session_persistence_failed")
    end

    emit_action_event(tenant, prospect, action)
    {:ok, :done}
  end

  defp resolve_response(
         tenant,
         account,
         _prospect,
         _action,
         attempt,
         %{"outcome" => "failed_safe"} = body
       ) do
    {:ok, _} =
      ActionAttempts.resolve(tenant, attempt, "failed_safe", %{
        external_evidence: body["external_evidence"] || %{},
        error_reason: body["error"] || body["session_health"]
      })

    cond do
      body["reauth_required"] ->
        LinkedIn.pause_account(tenant, account, "session_#{body["session_health"]}")
        {:error, {:reauth_required, body["session_health"]}}

      body["error"] in [
        "proxy_egress_mismatch",
        "proxy_fingerprint_mismatch",
        "proxy_timezone_mismatch"
      ] ->
        LinkedIn.pause_account(tenant, account, body["error"])
        {:error, {:proxy_verification_failed, body["error"]}}

      true ->
        {:error, {:failed_safe, body["error"]}}
    end
  end

  defp resolve_response(
         tenant,
         account,
         _prospect,
         _action,
         attempt,
         %{"outcome" => "outcome_unknown"} = body
       ) do
    {:ok, _} =
      ActionAttempts.resolve(tenant, attempt, "outcome_unknown", %{
        external_evidence: body["external_evidence"] || %{},
        error_reason: body["error"]
      })

    LinkedIn.pause_account(tenant, account, "action_outcome_unknown")
    {:error, {:outcome_unknown, attempt.id}}
  end

  defp resolve_response(tenant, account, _prospect, _action, attempt, _body) do
    {:ok, _attempt} =
      ActionAttempts.resolve(tenant, attempt, "outcome_unknown", %{
        error_reason: "invalid worker response",
        external_evidence: %{"response_shape_valid" => false}
      })

    LinkedIn.pause_account(tenant, account, "invalid_worker_response")
    {:error, {:outcome_unknown, attempt.id}}
  end

  defp fail_closed_connection(tenant, account, reason) do
    LinkedIn.pause_account(tenant, account, Atom.to_string(reason))
    {:error, {:connection_not_verified, reason}}
  end

  defp emit_action_event(tenant, prospect, action) do
    case @action_events[action] do
      nil ->
        :ok

      event_type ->
        Events.append(%{
          tenant: tenant,
          prospect_ref: prospect.prospect_ref,
          event_type: event_type,
          payload: %{"direction" => "outbound"},
          fit_score: prospect.fit_score,
          warmth_score: prospect.warmth_score
        })
    end
  end

  defp redact_params(params) do
    params
    |> stringify()
    |> Map.drop(["message_body", "comment_body", "note"])
  end

  defp stringify(map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)
end
