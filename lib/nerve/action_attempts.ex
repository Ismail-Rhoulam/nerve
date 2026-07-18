defmodule Nerve.ActionAttempts do
  @moduledoc "Durable idempotency ledger for external LinkedIn mutations."
  use Boundary, deps: [Nerve, Nerve.Repo, Nerve.Tenancy], exports: [ActionAttempt]

  import Ecto.Query
  alias Nerve.{Repo, Tenancy}
  alias Nerve.ActionAttempts.ActionAttempt
  alias Nerve.Tenancy.Tenant

  def create_attempt(%Tenant{} = tenant, attrs) do
    Tenancy.with_tenant(tenant, fn ->
      # with_tenant runs inside a transaction; a unique/FK violation must roll back to a
      # savepoint (not poison the whole transaction) so the caught {:error, changeset} survives.
      %ActionAttempt{}
      |> ActionAttempt.create_changeset(stringify(attrs) |> Map.put("tenant_id", tenant.id))
      |> Repo.insert(mode: :savepoint)
    end)
  end

  def fetch_by_key(%Tenant{} = tenant, linkedin_account_id, idempotency_key) do
    Tenancy.with_tenant(tenant, fn ->
      case Repo.get_by(ActionAttempt,
             linkedin_account_id: linkedin_account_id,
             idempotency_key: idempotency_key
           ) do
        nil -> :error
        attempt -> {:ok, attempt}
      end
    end)
  end

  def mark_dispatched(%Tenant{} = tenant, %ActionAttempt{} = attempt) do
    Tenancy.with_tenant(tenant, fn ->
      current =
        Repo.one!(
          from stored in ActionAttempt,
            where: stored.id == ^attempt.id,
            lock: "FOR UPDATE"
        )

      case current.outcome do
        "reserved" -> current |> ActionAttempt.dispatch_changeset() |> Repo.update()
        "dispatched" -> {:ok, current}
        _resolved -> {:error, :already_resolved}
      end
    end)
  end

  def mark_authorized(%Tenant{} = tenant, %ActionAttempt{} = attempt) do
    Tenancy.with_tenant(tenant, fn ->
      current =
        Repo.one!(
          from stored in ActionAttempt,
            where: stored.id == ^attempt.id,
            lock: "FOR UPDATE"
        )

      case current |> ActionAttempt.authorization_changeset() |> Repo.update() do
        {:ok, authorized} -> {:ok, authorized}
        {:error, _changeset} -> {:error, :mutation_authorization_unavailable}
      end
    end)
  end

  def resolve(%Tenant{} = tenant, %ActionAttempt{} = attempt, outcome, attrs \\ %{})
      when outcome in ~w(succeeded failed_safe outcome_unknown) do
    attrs =
      attrs
      |> stringify()
      |> Map.put("outcome", outcome)
      |> Map.put("resolved_at", DateTime.utc_now())

    Tenancy.with_tenant(tenant, fn ->
      current =
        Repo.one!(
          from stored in ActionAttempt,
            where: stored.id == ^attempt.id,
            lock: "FOR UPDATE"
        )

      if current.outcome == "dispatched" do
        current |> ActionAttempt.outcome_changeset(attrs) |> Repo.update()
      else
        {:error, :already_resolved}
      end
    end)
  end

  def fetch(%Tenant{} = tenant, id) do
    Tenancy.with_tenant(tenant, fn ->
      case Repo.get(ActionAttempt, id) do
        nil -> :error
        attempt -> {:ok, attempt}
      end
    end)
  end

  def fail_reserved(%Tenant{} = tenant, %ActionAttempt{} = attempt, reason) do
    Tenancy.with_tenant(tenant, fn ->
      current =
        Repo.one!(
          from stored in ActionAttempt,
            where: stored.id == ^attempt.id,
            lock: "FOR UPDATE"
        )

      if current.outcome == "reserved" do
        current
        |> ActionAttempt.outcome_changeset(%{
          outcome: "failed_safe",
          error_reason: inspect(reason),
          resolved_at: DateTime.utc_now()
        })
        |> Repo.update()
      else
        {:error, :already_dispatched}
      end
    end)
  end

  defp stringify(map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)
end
