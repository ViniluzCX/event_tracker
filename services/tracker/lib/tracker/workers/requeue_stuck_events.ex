defmodule Tracker.Workers.RequeueStuckEvents do
  @moduledoc """
  The safety net behind "accepted means recorded". Run by Oban's cron, it queues a delivery
  job again for every event that was accepted but has no job waiting or running, which can
  only happen if a job was lost (pruned, discarded in a crash, deleted).

  Normally it finds nothing. When it finds something it logs a warning, because a lost job
  is worth a look.
  """
  use Oban.Worker, queue: :maintenance, max_attempts: 1

  require Logger

  alias Tracker.Inbox

  @older_than_minutes 5
  @batch_size 500
  @ids_in_the_log 10

  # Args are optional and only used to run it by hand or in tests; the cron sends none.
  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    stats =
      Inbox.requeue_stuck_events(
        older_than_minutes: Map.get(args, "older_than_minutes", @older_than_minutes),
        limit: Map.get(args, "limit", @batch_size)
      )

    log_what_was_found(stats)
    {:ok, stats}
  end

  defp log_what_was_found(%{enqueued: []}), do: :ok

  defp log_what_was_found(%{enqueued: ids} = stats) do
    Logger.warning(
      "RequeueStuckEvents: #{length(ids)} of #{stats.found} events had no active job and were " <>
        "queued again (first ids: #{ids |> Enum.take(@ids_in_the_log) |> Enum.join(", ")})"
    )
  end
end
