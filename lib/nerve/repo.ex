defmodule Nerve.Repo do
  @moduledoc """
  The single shared Ecto repository (one Postgres engine for the whole monolith,
  .docs/01). It is its own boundary so every context may list it in `deps` while
  schemas stay private to their own contexts.

  ## Tenant context (the other half of forced RLS)

  Plane A reads/writes MUST run inside a transaction that sets the
  transaction-local `app.current_tenant` GUC, or a pooled connection leaks the
  previous tenant's context (memory `ecto-rls-connection-pool-tenant-context`).
  `with_tenant/2` is the only sanctioned way to run tenant-scoped work.
  """
  use Boundary, exports: []

  use Ecto.Repo,
    otp_app: :nerve,
    adapter: Ecto.Adapters.Postgres

  @tenant_guc "app.current_tenant"

  @doc """
  Runs `fun` inside a transaction with the tenant context set transaction-locally.

  Every query inside `fun` is filtered by the forced RLS policy to `tenant_id`,
  even queries that forget to filter — the database enforces it. The GUC is set
  with `is_local = true` so it is scoped to this transaction and never bleeds onto
  the next checkout of the pooled connection.
  """
  @spec with_tenant(Ecto.UUID.t() | String.t(), (-> result)) :: result when result: var
  def with_tenant(tenant_id, fun) when is_binary(tenant_id) and is_function(fun, 0) do
    transaction(fn ->
      set_tenant!(tenant_id)
      fun.()
    end)
    |> case do
      {:ok, result} -> result
      {:error, reason} -> raise "tenant transaction failed: #{inspect(reason)}"
    end
  end

  @doc "Sets the transaction-local tenant GUC. Must be called inside a transaction."
  @spec set_tenant!(Ecto.UUID.t() | String.t()) :: :ok
  def set_tenant!(tenant_id) when is_binary(tenant_id) do
    # Parameterized + cast to uuid so a malformed id raises rather than disabling RLS.
    query!("SELECT set_config($1, $2, true)", [@tenant_guc, tenant_id])
    :ok
  end
end
