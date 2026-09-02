defmodule Nerve.Scheduler.ActionCap do
  @moduledoc "PostgreSQL-authoritative action reservations shared by every BEAM node."

  import Ecto.Query

  alias Nerve.{LinkedIn, Repo, Tenancy}
  alias Nerve.ActionAttempts.ActionAttempt
  alias Nerve.LinkedIn.LinkedInAccount
  alias Nerve.Scheduler.{Counters, Reservation}

  @hard_daily_cap 30
  @weekly_conn_cap 20
  @reservation_ttl_seconds 10 * 60

  def reserve(tenant_id, account_id, type, opts \\ [])
      when is_binary(tenant_id) and is_binary(account_id) and is_atom(type) do
    tenant = Tenancy.get_tenant!(tenant_id)
    action_attempt_id = Keyword.get(opts, :action_attempt_id)
    reservation_id = Keyword.get(opts, :reservation_id, Ecto.UUID.generate())
    now = Keyword.get(opts, :now, DateTime.utc_now())

    transaction(tenant_id, fn ->
      case existing_reservation(action_attempt_id) do
        %Reservation{state: state} when state in ~w(reserved consumed outcome_unknown) ->
          :ok

        %Reservation{state: "released"} ->
          Repo.rollback(:reservation_released)

        nil ->
          account =
            Repo.one!(
              from account in LinkedInAccount,
                where: account.id == ^account_id,
                lock: "FOR UPDATE"
            )

          reserve_locked(tenant, account, type, action_attempt_id, reservation_id, now, opts)
      end
    end)
  end

  def daily_remaining(tenant_id, account_id) do
    tenant = Tenancy.get_tenant!(tenant_id)
    account = LinkedIn.get_account!(tenant, account_id)
    today = local_date(account.timezone, DateTime.utc_now())

    Tenancy.with_tenant(tenant, fn ->
      counters = Repo.get(Counters, account_id)

      count =
        if counters && counters.day == today,
          do: counters.daily_count,
          else: 0

      max(0, daily_cap(account, today) - count)
    end)
  end

  def release(tenant_id, action_attempt_id),
    do: settle(tenant_id, action_attempt_id, "released")

  def consume(tenant_id, action_attempt_id),
    do: settle(tenant_id, action_attempt_id, "consumed")

  def mark_unknown(tenant_id, action_attempt_id),
    do: settle(tenant_id, action_attempt_id, "outcome_unknown")

  def authorize_reservation(tenant_id, action_attempt_id, now \\ DateTime.utc_now()) do
    transaction(tenant_id, fn ->
      reservation =
        Repo.one(
          from reservation in Reservation,
            where: reservation.action_attempt_id == ^action_attempt_id,
            lock: "FOR UPDATE"
        )

      case reservation do
        %Reservation{state: "reserved", expires_at: expires_at} ->
          if DateTime.compare(expires_at, now) == :gt,
            do: :ok,
            else: Repo.rollback(:quota_reservation_expired)

        %Reservation{state: state} ->
          Repo.rollback({:quota_reservation_not_active, state})

        nil ->
          Repo.rollback(:quota_reservation_missing)
      end
    end)
  end

  def reconcile_expired(tenant_id, now \\ DateTime.utc_now()) do
    transaction(tenant_id, fn ->
      from(reservation in Reservation,
        where: reservation.state == "reserved" and reservation.expires_at <= ^now,
        order_by: [asc: reservation.expires_at],
        lock: "FOR UPDATE SKIP LOCKED"
      )
      |> Repo.all()
      |> Enum.map(&reconcile_expired_locked/1)
    end)
  end

  defp reserve_locked(tenant, account, type, action_attempt_id, reservation_id, now, opts) do
    if account.status != "active" or account.health_status != "healthy" do
      Repo.rollback(:account_unavailable)
    end

    day = local_date(account.timezone, now)
    week_start = Date.beginning_of_week(day)
    counters = lock_counters(tenant.id, account.id, day, week_start)

    cond do
      counters.daily_count >= daily_cap(account, day) ->
        Repo.rollback(:daily_cap)

      type == :connection_request and counters.weekly_conn_count >= @weekly_conn_cap ->
        Repo.rollback(:weekly_cap)

      true ->
        updated =
          counters
          |> Counters.changeset(%{
            day: day,
            daily_count: counters.daily_count + 1,
            week_start: week_start,
            weekly_conn_count:
              counters.weekly_conn_count + if(type == :connection_request, do: 1, else: 0)
          })
          |> Repo.update()

        insert_reservation = Keyword.get(opts, :insert_reservation, &Repo.insert/1)

        with {:ok, _counters} <- updated,
             {:ok, _reservation} <-
               %Reservation{}
               |> Reservation.changeset(%{
                 id: reservation_id,
                 tenant_id: tenant.id,
                 linkedin_account_id: account.id,
                 action_attempt_id: action_attempt_id,
                 action_type: Atom.to_string(type),
                 day: day,
                 week_start: week_start,
                 state: "reserved",
                 expires_at: DateTime.add(now, @reservation_ttl_seconds, :second)
               })
               |> insert_reservation.() do
          :ok
        else
          {:error, reason} -> Repo.rollback({:reservation_persistence_failed, reason})
        end
    end
  end

  defp reconcile_expired_locked(%Reservation{action_attempt_id: nil} = reservation),
    do: settle_reserved(reservation, "released")

  defp reconcile_expired_locked(reservation) do
    attempt =
      Repo.one(
        from attempt in ActionAttempt,
          where: attempt.id == ^reservation.action_attempt_id,
          lock: "FOR UPDATE"
      )

    case attempt && attempt.outcome do
      "reserved" ->
        attempt
        |> Ecto.Changeset.change(%{
          outcome: "failed_safe",
          error_reason: "quota reservation expired before dispatch",
          resolved_at: DateTime.utc_now()
        })
        |> Repo.update!()

        settle_reserved(reservation, "released")

      "dispatched" ->
        attempt
        |> Ecto.Changeset.change(%{
          outcome: "outcome_unknown",
          error_reason: "dispatched attempt expired without a durable result",
          resolved_at: DateTime.utc_now()
        })
        |> Repo.update!()

        settle_reserved(reservation, "outcome_unknown")

      "failed_safe" ->
        settle_reserved(reservation, "released")

      "succeeded" ->
        settle_reserved(reservation, "consumed")

      "outcome_unknown" ->
        settle_reserved(reservation, "outcome_unknown")

      _missing ->
        settle_reserved(reservation, "released")
    end
  end

  defp settle(tenant_id, action_attempt_id, target_state) do
    transaction(tenant_id, fn ->
      reservation =
        Repo.one(
          from reservation in Reservation,
            where: reservation.action_attempt_id == ^action_attempt_id,
            lock: "FOR UPDATE"
        )

      case reservation do
        nil ->
          Repo.rollback(:reservation_not_found)

        %Reservation{state: ^target_state} ->
          :ok

        %Reservation{state: "reserved"} = reservation ->
          settle_reserved(reservation, target_state)

        %Reservation{} ->
          Repo.rollback(:reservation_already_settled)
      end
    end)
  end

  defp settle_reserved(reservation, "released") do
    counters =
      Repo.one!(
        from counters in Counters,
          where: counters.linkedin_account_id == ^reservation.linkedin_account_id,
          lock: "FOR UPDATE"
      )

    daily_count =
      if counters.day == reservation.day,
        do: max(0, counters.daily_count - 1),
        else: counters.daily_count

    weekly_count =
      if counters.week_start == reservation.week_start and
           reservation.action_type == "connection_request",
         do: max(0, counters.weekly_conn_count - 1),
         else: counters.weekly_conn_count

    with {:ok, _counters} <-
           counters
           |> Counters.changeset(%{
             daily_count: daily_count,
             weekly_conn_count: weekly_count
           })
           |> Repo.update(),
         {:ok, _reservation} <-
           reservation
           |> Reservation.changeset(%{
             state: "released",
             released_at: DateTime.utc_now()
           })
           |> Repo.update() do
      :ok
    else
      {:error, reason} -> Repo.rollback({:reservation_settlement_failed, reason})
    end
  end

  defp settle_reserved(reservation, target_state)
       when target_state in ~w(consumed outcome_unknown) do
    attrs =
      %{state: target_state}
      |> then(fn attrs ->
        if target_state == "consumed",
          do: Map.put(attrs, :consumed_at, DateTime.utc_now()),
          else: attrs
      end)

    case reservation |> Reservation.changeset(attrs) |> Repo.update() do
      {:ok, _reservation} -> :ok
      {:error, reason} -> Repo.rollback({:reservation_settlement_failed, reason})
    end
  end

  defp existing_reservation(nil), do: nil

  defp existing_reservation(action_attempt_id) do
    Repo.one(
      from reservation in Reservation,
        where: reservation.action_attempt_id == ^action_attempt_id,
        lock: "FOR UPDATE"
    )
  end

  defp lock_counters(tenant_id, account_id, day, week_start) do
    case Repo.one(
           from counters in Counters,
             where: counters.linkedin_account_id == ^account_id,
             lock: "FOR UPDATE"
         ) do
      nil ->
        %Counters{}
        |> Counters.changeset(%{
          linkedin_account_id: account_id,
          tenant_id: tenant_id,
          day: day,
          daily_count: 0,
          week_start: week_start,
          weekly_conn_count: 0
        })
        |> Repo.insert!(on_conflict: :nothing, conflict_target: :linkedin_account_id)

        Repo.one!(
          from counters in Counters,
            where: counters.linkedin_account_id == ^account_id,
            lock: "FOR UPDATE"
        )

      counters ->
        roll_counters(counters, day, week_start)
    end
  end

  defp roll_counters(counters, day, week_start) do
    attrs = %{
      day: day,
      daily_count: if(counters.day == day, do: counters.daily_count, else: 0),
      week_start: week_start,
      weekly_conn_count:
        if(counters.week_start == week_start, do: counters.weekly_conn_count, else: 0)
    }

    case counters |> Counters.changeset(attrs) |> Repo.update() do
      {:ok, counters} -> counters
      {:error, reason} -> Repo.rollback({:counter_roll_failed, reason})
    end
  end

  defp daily_cap(%{warmup_started_on: nil}, _today), do: 5

  defp daily_cap(%{warmup_started_on: started}, today) do
    case Date.diff(today, started) do
      days when days < 7 -> 5
      days when days < 14 -> 10
      days when days < 21 -> 20
      days when days < 28 -> 25
      _ -> @hard_daily_cap
    end
  end

  defp local_date(timezone, now) do
    case DateTime.shift_zone(now, timezone, Tz.TimeZoneDatabase) do
      {:ok, datetime} -> DateTime.to_date(datetime)
      _ -> Repo.rollback(:invalid_timezone)
    end
  end

  defp transaction(tenant_id, fun) do
    Repo.transaction(fn ->
      Repo.set_tenant!(tenant_id)
      fun.()
    end)
    |> case do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end
end
