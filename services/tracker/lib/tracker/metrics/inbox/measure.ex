defmodule Tracker.Metrics.Inbox.Measure do
  @moduledoc false
  # Three small queries, each matching a partial index of events_inbox: received (the
  # pending index), and failed or dead (their own). The status is written into the SQL as
  # a constant, because the database only uses a partial index when it can see that the
  # query implies the index's condition. `stored` is not counted here: it is the biggest
  # group and keeps growing, so it is a counter the worker increments.
  import Ecto.Query

  alias Tracker.Inbox.Event
  alias Tracker.Repo

  require Logger

  def call do
    received = Repo.one(from e in Event, where: fragment("status = 'received'"), select: count())

    oldest =
      Repo.one(
        from e in Event, where: fragment("status = 'received'"), select: min(e.received_at)
      )

    given_up =
      Repo.all(
        from e in Event,
          where: fragment("status IN ('failed', 'dead')"),
          group_by: e.status,
          select: {e.status, count()}
      )
      |> Map.new()

    publish_count(:received, received)
    publish_count(:failed, Map.get(given_up, :failed, 0))
    publish_count(:dead, Map.get(given_up, :dead, 0))
    publish_age(oldest)
  rescue
    # A poller drops a measurement that raises. A database hiccup must not end the metrics.
    error ->
      Logger.warning("inbox metrics could not be read: #{Exception.message(error)}")
      :ok
  end

  defp publish_count(status, count) do
    :telemetry.execute([:tracker, :inbox, :status], %{count: count}, %{status: status})
  end

  defp publish_age(nil), do: execute_age(0)

  defp publish_age(received_at) do
    execute_age(max(DateTime.diff(DateTime.utc_now(), received_at, :millisecond) / 1000, 0))
  end

  defp execute_age(seconds) do
    :telemetry.execute([:tracker, :inbox, :oldest_received], %{age_seconds: seconds}, %{})
  end
end
