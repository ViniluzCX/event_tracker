defmodule Tracker.Workers.StoreEvent do
  @moduledoc """
  Sends an inbox event to the event-store. Only the inbox id travels in the job; the
  payload is read from the inbox when the job runs.

  Enqueued by `Tracker.Inbox.accept/2`. It does nothing yet: running it is phase 4,
  and no Oban queue is enabled until then.
  """
  use Oban.Worker, queue: :ingestion, max_attempts: 10

  @impl Oban.Worker
  def perform(%Oban.Job{}), do: raise("Tracker.Workers.StoreEvent is not implemented yet")
end
