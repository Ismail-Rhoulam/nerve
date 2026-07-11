defmodule Nerve.Scheduler.Window do
  @moduledoc """
  The business-hours gate (.docs/05 invariant #1): actions only dispatch inside the
  user's local 08:00–19:00. Returns `:open`, `{:wait, seconds}` before the window,
  or `:closed_for_today` after it. An unknown timezone fails closed (never fire).
  """
  alias Nerve.Tenancy.Tenant
  alias Nerve.LinkedIn.LinkedInAccount

  @open_hour 8
  @close_hour 19

  @spec status(Tenant.t() | String.t()) :: :open | {:wait, non_neg_integer()} | :closed_for_today
  def status(%Tenant{timezone: tz}), do: status(tz)
  def status(%LinkedInAccount{timezone: tz}), do: status(tz)

  def status(tz) when is_binary(tz) do
    case DateTime.now(tz, Tz.TimeZoneDatabase) do
      {:ok, now} -> classify(now)
      _ -> :closed_for_today
    end
  end

  defp classify(%DateTime{hour: hour} = now) do
    cond do
      hour < @open_hour -> {:wait, seconds_until_open(now)}
      hour >= @close_hour -> :closed_for_today
      true -> :open
    end
  end

  defp seconds_until_open(now) do
    open = %{now | hour: @open_hour, minute: 0, second: 0, microsecond: {0, 0}}
    max(0, DateTime.diff(open, now, :second))
  end

  @doc "True if `at` (a DateTime in the tenant tz) falls inside the active window."
  def open_at?(%DateTime{hour: hour}), do: hour >= @open_hour and hour < @close_hour
end
