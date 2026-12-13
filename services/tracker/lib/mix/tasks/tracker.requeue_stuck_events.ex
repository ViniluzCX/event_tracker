defmodule Mix.Tasks.Tracker.RequeueStuckEvents do
  @shortdoc "Queues a delivery job again for events that lost theirs"

  @moduledoc """
  Does now what the five-minute cron does: queues a job again for every accepted event
  that has no job waiting or running. Safe to run at any time.

      mix tracker.requeue_stuck_events
      mix tracker.requeue_stuck_events --older-than-minutes 0 --limit 100

  `--older-than-minutes` (default 5) is how long an event must have been waiting, and
  `--limit` (default 500) caps the events handled in one run.
  """
  use Mix.Task

  alias Tracker.Inbox

  @switches [older_than_minutes: :integer, limit: :integer]

  @impl Mix.Task
  def run(args) do
    options = parse_options(args)

    Tracker.MixTasks.start_app_without_job_queues()

    options
    |> Inbox.requeue_stuck_events()
    |> summarize()
    |> Mix.shell().info()
  end

  defp parse_options(args) do
    case OptionParser.parse(args, strict: @switches) do
      {options, [], []} ->
        validate(options)

      _unknown_or_extra ->
        Mix.raise("usage: mix tracker.requeue_stuck_events [--older-than-minutes N] [--limit N]")
    end
  end

  defp validate(options) do
    case {Keyword.get(options, :older_than_minutes, 0), Keyword.get(options, :limit, 1)} do
      {minutes, limit} when minutes >= 0 and limit >= 1 ->
        options

      _out_of_range ->
        Mix.raise("--older-than-minutes must be 0 or more and --limit must be 1 or more")
    end
  end

  defp summarize(%{found: 0}), do: "No stuck events: every accepted event has a job."

  defp summarize(stats) do
    """
    Found #{stats.found} stuck event(s):
      #{length(stats.enqueued)} queued again
      #{stats.already_queued} already had a job by the time it looked
      #{stats.no_longer_pending} were no longer waiting
    """
    |> String.trim_trailing()
  end
end
