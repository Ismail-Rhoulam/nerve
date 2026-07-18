defmodule Nerve.Scheduler.Window do
  @moduledoc "Account-local business-window scheduling and final dispatch deadlines."

  alias Nerve.LinkedIn.LinkedInAccount
  alias Nerve.Tenancy.Tenant

  @open_time ~T[08:00:00]
  @close_time ~T[19:00:00]

  @type decision :: {:open, DateTime.t()} | {:wait, pos_integer()} | {:error, :invalid_timezone}

  def decision(subject, now \\ DateTime.utc_now())
  def decision(%Tenant{timezone: timezone}, now), do: decision(timezone, now)
  def decision(%LinkedInAccount{timezone: timezone}, now), do: decision(timezone, now)

  def decision(timezone, %DateTime{} = now) when is_binary(timezone) do
    with {:ok, local_now} <- DateTime.shift_zone(now, timezone, Tz.TimeZoneDatabase) do
      classify(local_now, now, timezone)
    else
      _ -> {:error, :invalid_timezone}
    end
  end

  def status(subject, now \\ DateTime.utc_now()) do
    case decision(subject, now) do
      {:open, _deadline} -> :open
      other -> other
    end
  end

  defp classify(local_now, utc_now, timezone) do
    local_time = DateTime.to_time(local_now)

    cond do
      Time.compare(local_time, @open_time) == :lt ->
        wait_until(DateTime.to_date(local_now), utc_now, timezone)

      Time.compare(local_time, @close_time) != :lt ->
        wait_until(Date.add(DateTime.to_date(local_now), 1), utc_now, timezone)

      true ->
        case local_datetime(DateTime.to_date(local_now), @close_time, timezone) do
          {:ok, close_at} -> {:open, DateTime.shift_zone!(close_at, "Etc/UTC")}
          {:error, _reason} -> {:error, :invalid_timezone}
        end
    end
  end

  defp wait_until(date, utc_now, timezone) do
    case local_datetime(date, @open_time, timezone) do
      {:ok, opens_at} ->
        seconds =
          opens_at
          |> DateTime.shift_zone!("Etc/UTC")
          |> DateTime.diff(utc_now, :second)
          |> max(1)

        {:wait, seconds}

      {:error, _reason} ->
        {:error, :invalid_timezone}
    end
  end

  defp local_datetime(date, time, timezone) do
    case DateTime.new(date, time, timezone, Tz.TimeZoneDatabase) do
      {:ok, datetime} -> {:ok, datetime}
      {:ambiguous, first, _second} -> {:ok, first}
      {:gap, _before, after_gap} -> {:ok, after_gap}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "True when a timezone-aware local DateTime falls inside the active window."
  def open_at?(%DateTime{} = datetime) do
    time = DateTime.to_time(datetime)
    Time.compare(time, @open_time) != :lt and Time.compare(time, @close_time) == :lt
  end
end
