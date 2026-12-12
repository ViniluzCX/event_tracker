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

  @doc """
  Queues the job that delivers a `:received` event, unless one is already waiting or
  running for it. Returns `{:ok, :enqueued}`, `{:ok, :already_queued}`, or
  `{:error, :not_found}` / `{:error, :not_pending}` (the event is no longer `:received`).

  Safe to call twice, and at the same time from several places: at most one active job
  exists per event.
  """
  @spec enqueue_store_job(term()) ::
          {:ok, :enqueued | :already_queued} | {:error, :not_found | :not_pending}
  defdelegate enqueue_store_job(id), to: Event.EnqueueJob, as: :call

  @doc "The event with this id, or `{:error, :not_found}` (also for a malformed id)."
  @spec get_event(term()) :: {:ok, Event.t()} | {:error, :not_found}
  defdelegate get_event(id), to: Event.Get, as: :call

  @doc """
  Records where an event is in its delivery: `:status`, `:attempts`, and optionally
  `:last_error` and `:stored_at` (required when the status is `:stored`).

  It only changes an event that is still `:received`, in one conditional statement, so
  an event that was stored, failed or died is never overwritten, even by two workers
  racing. Returns the updated event, or `{:error, :not_found}`, `{:error, :not_pending}`
  (it is no longer `:received`) or `{:error, changeset}` for invalid values.
  """
  @spec update_event_delivery(term(), map()) ::
          {:ok, Event.t()} | {:error, :not_found | :not_pending | Ecto.Changeset.t()}
  defdelegate update_event_delivery(id, attrs), to: Event.Update, as: :call
end
