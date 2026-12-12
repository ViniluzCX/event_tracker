defmodule Mix.Tasks.Tracker.RequeueDeadEvents do
  @shortdoc "Gives dead events another round of delivery"

  @moduledoc """
  A dead event ran out of delivery attempts. Once the cause is fixed (the event-store was
  down, the internal token was wrong), this makes it received again with its attempts back
  to zero and queues its job.

      mix tracker.requeue_dead_events <id>     # one event
      mix tracker.requeue_dead_events --all    # every dead event (up to 1000)

  A failed event cannot be revived: the event-store refused it for good.
  """
  use Mix.Task

  alias Tracker.Inbox

  @impl Mix.Task
  def run(["--all"]) do
    Tracker.MixTasks.start_app_without_job_queues()

    case Inbox.list_dead_events() do
      [] ->
        Mix.shell().info("No dead events.")

      dead_events ->
        revived = Enum.count(dead_events, &match?({:ok, _}, Inbox.requeue_dead_event(&1.id)))

        Mix.shell().info(
          "#{revived} of #{length(dead_events)} dead event(s) are waiting for delivery again."
        )
    end
  end

  def run([id]) when id != "--all" do
    Tracker.MixTasks.start_app_without_job_queues()

    case Inbox.requeue_dead_event(id) do
      {:ok, event} ->
        Mix.shell().info("Event #{event.id} is waiting for delivery again.")

      {:error, :not_dead} ->
        Mix.raise("event #{id} is not dead, so it cannot be revived")

      {:error, :not_found} ->
        Mix.raise("no event with id #{inspect(id)}")
    end
  end

  def run(_args), do: Mix.raise("usage: mix tracker.requeue_dead_events <id> | --all")
end
