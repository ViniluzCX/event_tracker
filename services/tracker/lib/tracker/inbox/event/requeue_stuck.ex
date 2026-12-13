defmodule Tracker.Inbox.Event.RequeueStuck do
  @moduledoc false
  alias Tracker.Inbox

  def call(opts) do
    stuck_events = Inbox.list_stuck_events(opts)
    outcomes = Enum.map(stuck_events, &enqueue_job/1)

    %{
      found: length(stuck_events),
      enqueued: for({id, :enqueued} <- outcomes, do: id),
      already_queued: Enum.count(outcomes, &match?({_id, :already_queued}, &1)),
      no_longer_pending: Enum.count(outcomes, &match?({_id, :no_longer_pending}, &1))
    }
  end

  # Between listing and queuing, the event may have been queued by someone else or even
  # finished: both are fine, and are counted so the caller can see them.
  defp enqueue_job(event) do
    case Inbox.enqueue_store_job(event.id) do
      {:ok, outcome} ->
        {event.id, outcome}

      {:error, _not_pending_or_gone} ->
        {event.id, :no_longer_pending}
    end
  end
end
