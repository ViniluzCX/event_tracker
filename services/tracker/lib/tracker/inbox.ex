defmodule Tracker.Inbox do
  @moduledoc """
  The events waiting to be stored. This is the only entry point: callers use these
  functions and never the modules under `Tracker.Inbox.Event`.
  """
  alias Tracker.Inbox.Event

  @type result :: {:created, Event.t()} | {:found, Event.t()} | {:conflict, Event.t()}

  @doc """
  Finds the event in the inbox or creates it, and queues its job. Takes a parsed
  event (the result of `Tracker.Ingestion.EventParams.validate_and_normalize/3`).

    * `{:created, event}`: new. The row and its job were written in one transaction,
      so an event that exists always has its job.
    * `{:found, event}`: already there with the same payload. Nothing was written;
      `event` is the stored row, with its current status and original `received_at`.
    * `{:conflict, event}`: the same (source, id) is there with a different payload.

  The unique index on (source, event_id) decides a race between identical requests:
  `ON CONFLICT DO NOTHING` inserts nothing when the event is already there, and the
  job is queued only when a row was really inserted. A database failure raises.

  `received_at` is truncated to milliseconds, the precision the event-store keeps.
  """
  @spec find_or_create_event(map(), DateTime.t()) :: result()
  def find_or_create_event(parsed_event, received_at \\ DateTime.utc_now()) do
    Event.FindOrCreate.call(parsed_event, received_at)
  end
end
