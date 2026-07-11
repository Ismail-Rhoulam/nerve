defmodule Nerve.BrowserOps do
  @moduledoc """
  Dispatch of atomic LinkedIn actions to the Node Playwright worker pool (.docs/02).
  All decisions stay in Elixir; the worker is thin. This module:

    * resolves the tenant's pinned proxy (ProxyControl) and meters usage;
    * sends ONE atomic action and frees the slot;
    * routes an expired/challenged session to re-auth (never acts on a dead session);
    * emits the corresponding OUTBOUND event (tagged so it never inflates warmth);
    * exposes the two shift-manager telemetry numbers (queue depth, slot utilization).
  """
  use Boundary,
    deps: [
      Nerve,
      Nerve.Repo,
      Nerve.Tenancy,
      Nerve.Events,
      Nerve.Prospects,
      Nerve.LinkedInAccounts
    ],
    exports: []

  alias Nerve.{Events, LinkedInAccounts, Repo, Tenancy}
  alias Nerve.LinkedInAccounts.Account
  alias Nerve.Tenancy.Tenant
  alias Nerve.Prospects.Prospect
  alias Nerve.BrowserOps.{ActionAttempt, Assignment, Client, ProxyControl}

  # Action → its catalog-valid OUTBOUND event (profile_view has no catalog event).
  # Comments and messages are deliberately ABSENT: `comment_posted` / `message_sent`
  # are emitted only by `Outreach.mark_dispatched/2` AFTER the human approval gate —
  # never from a bare action dispatch. So even a future stage that asked BrowserOps
  # to "comment" could not post one without an approved draft.
  @action_events %{
    "follow" => "followed",
    "like" => "post_liked",
    "connection_request" => "connection_sent"
  }

  @doc """
  Dispatches one atomic action for `prospect`. Returns `{:ok, :done}`,
  `{:error, {:reauth_required, health}}` (session dead — route to re-auth, NOT a
  failed action), or `{:error, reason}` (transport/502 — let Oban retry).
  """
  @spec dispatch(Tenant.t(), Prospect.t(), atom() | String.t(), map(), keyword()) ::
          {:ok, :done} | {:error, term()}
  def dispatch(%Tenant{} = tenant, %Prospect{} = prospect, action, params \\ %{}, opts \\ []) do
    action = to_string(action)
    dry_run = Keyword.get(opts, :dry_run, false)
    params = stringify(params)

    with {:ok, account} <- account_for(tenant, opts) do
      case ProxyControl.endpoint_for(tenant, account) do
        {:ok, proxy_url} ->
          dispatch_with_proxy(tenant, account, prospect, action, params, proxy_url, dry_run)

        {:error, reason} when reason in [:proxy_not_configured, :proxy_not_active] ->
          pause_account(tenant, account, reason)
          {:error, {:account_paused, reason}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @doc "Assigns the account's dedicated proxy endpoint. Used by onboarding/tests."
  @spec provision_account_proxy(Tenant.t(), Account.t(), String.t(), String.t() | nil) ::
          {:ok, Nerve.BrowserOps.Assignment.t()} | {:error, Ecto.Changeset.t()}
  def provision_account_proxy(
        %Tenant{} = tenant,
        %Account{} = account,
        proxy_url,
        provider_ref \\ nil
      ) do
    ProxyControl.provision(tenant, account, proxy_url, provider_ref)
  end

  @doc "Returns the dedicated proxy assignment for a LinkedIn account, when configured."
  @spec proxy_assignment_for(Tenant.t(), Account.t()) :: Assignment.t() | nil
  def proxy_assignment_for(%Tenant{} = tenant, %Account{} = account) do
    ProxyControl.assignment_for(tenant, account)
  end

  @doc "Periodic measurement: polls the pool and emits the queue-depth/utilization telemetry."
  def emit_pool_telemetry do
    case Client.metrics() do
      {:ok, %{"queue_depth" => q, "slot_utilization" => u}} ->
        :telemetry.execute([:nerve, :browser_pool], %{queue_depth: q, slot_utilization: u}, %{})

      _ ->
        :ok
    end
  rescue
    # A pool hiccup (or no pool yet) must never crash the telemetry poller.
    _ -> :ok
  end

  defp emit_action_event(tenant, prospect, action) do
    case Map.get(@action_events, action) do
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

  defp account_for(%Tenant{} = tenant, opts) do
    case Keyword.get(opts, :linkedin_account) do
      %Account{} = account -> {:ok, account}
      nil -> LinkedInAccounts.default(tenant)
    end
  end

  defp dispatch_with_proxy(
         %Tenant{} = tenant,
         %Account{} = account,
         %Prospect{} = prospect,
         action,
         params,
         proxy_url,
         dry_run
       ) do
    with {:ok, attempt} <- create_attempt(tenant, account, prospect, action, params) do
      case Client.execute(action, account.id, params, proxy_url, dry_run, attempt.id) do
        {:ok, %{"ok" => true, "session_health" => "ok"}} ->
          mark_attempt(tenant, attempt, "done", %{})
          ProxyControl.meter(tenant, account)
          emit_action_event(tenant, prospect, action)
          {:ok, :done}

        {:ok, %{"ok" => false, "reauth_required" => true} = body} ->
          mark_attempt(tenant, attempt, "failed_safe", body)
          {:error, {:reauth_required, body["session_health"]}}

        {:error, {:action_failed, %{"outcome" => "outcome_unknown"} = body}} ->
          mark_attempt(tenant, attempt, "outcome_unknown", body)
          {:error, {:outcome_unknown, body}}

        {:error, {:action_failed, body}} ->
          mark_attempt(tenant, attempt, "failed_safe", body)
          {:error, {:failed_safe, body}}

        {:error, reason} ->
          mark_attempt(tenant, attempt, "outcome_unknown", %{"reason" => inspect(reason)})
          {:error, {:outcome_unknown, reason}}
      end
    end
  end

  defp pause_account(%Tenant{} = tenant, %Account{} = account, reason) do
    LinkedInAccounts.pause(tenant, account, reason, "unknown")
  end

  defp create_attempt(
         %Tenant{} = tenant,
         %Account{} = account,
         %Prospect{} = prospect,
         action,
         params
       ) do
    Tenancy.with_tenant(tenant, fn ->
      %ActionAttempt{}
      |> ActionAttempt.create_changeset(%{
        tenant_id: tenant.id,
        linkedin_account_id: account.id,
        prospect_id: prospect.id,
        action: action,
        status: "pending",
        request_params: params
      })
      |> Repo.insert()
    end)
  end

  defp mark_attempt(%Tenant{} = tenant, %ActionAttempt{} = attempt, status, response) do
    Tenancy.with_tenant(tenant, fn ->
      attempt
      |> ActionAttempt.status_changeset(%{
        status: status,
        response: response || %{},
        error: attempt_error(response)
      })
      |> Repo.update()
    end)
  end

  defp attempt_error(%{"error" => error}) when is_binary(error), do: error
  defp attempt_error(%{"reason" => reason}) when is_binary(reason), do: reason
  defp attempt_error(_response), do: nil

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
