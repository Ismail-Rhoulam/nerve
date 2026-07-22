defmodule Nerve.Events.Writer do
  @moduledoc """
  The ONLY module permitted to INSERT into the Plane B `events` table. Private to
  `Nerve.Events` (never exported), so the single compiling write path is
  `Nerve.Events.append/1`, which always screens through the PII Gate first.
  The table grants give nerve_app INSERT only — UPDATE/DELETE are revoked — so
  even a bug cannot mutate history.
  """
  import Ecto.Query
  alias Nerve.Repo
  alias Nerve.Events.Event

  @doc "Inserts a pre-screened, PII-free Plane B row."
  @spec insert(map()) :: {:ok, Event.t()} | {:error, Ecto.Changeset.t()}
  def insert(attrs) do
    attrs
    |> Event.insert_changeset()
    |> Repo.insert(
      on_conflict: :nothing,
      conflict_target: [:event_id, :occurred_at]
    )
  end

  @doc "Reads the latest events for a prospect_ref (read-only; Plane B is append-only)."
  @spec for_prospect(String.t(), keyword()) :: [Event.t()]
  def for_prospect(prospect_ref, opts \\ []) do
    limit = Keyword.get(opts, :limit, 200)

    Repo.all(
      from e in Event,
        where: e.prospect_ref == ^prospect_ref,
        order_by: [desc: e.occurred_at],
        limit: ^limit
    )
  end

  @doc "Counts events of a type for a tenant_ref since a timestamp (funnel metrics)."
  @spec count_since(String.t(), String.t(), DateTime.t()) :: non_neg_integer()
  def count_since(tenant_ref, event_type, since) do
    Repo.aggregate(
      from(e in Event,
        where:
          e.tenant_ref == ^tenant_ref and e.event_type == ^event_type and e.occurred_at >= ^since
      ),
      :count
    )
  end
end
