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

  @doc """
  The `:received` events that are older than `:older_than_minutes` (default 5) and have no
  job waiting or running, oldest first, at most `:limit` (default 500).

  A received event and its job are created in one transaction, so a received event
  without an active job means the job was lost: pruned, discarded after a crash, or
  deleted. Such an event would wait forever.
  """
  @spec list_stuck_events(keyword()) :: [Event.t()]
  defdelegate list_stuck_events(opts \\ []), to: Event.ListStuck, as: :call

  @doc """
  Queues a job again for every stuck event (see `list_stuck_events/1`, same options) and
  says what it did: `found`, the ids it `enqueued`, how many already had a job by the time
  it looked (`already_queued`) and how many were no longer waiting (`no_longer_pending`).

  Safe to run at any time and from several places: it never leaves an event with two
  active jobs, so it never doubles its retries.
  """
  @spec requeue_stuck_events(keyword()) :: %{
          found: non_neg_integer(),
          enqueued: [String.t()],
          already_queued: non_neg_integer(),
          no_longer_pending: non_neg_integer()
        }
  defdelegate requeue_stuck_events(opts \\ []), to: Event.RequeueStuck, as: :call

  @doc "The `:dead` events, oldest first, at most `:limit` (default 1000)."
  @spec list_dead_events(keyword()) :: [Event.t()]
  defdelegate list_dead_events(opts \\ []), to: Event.ListDead, as: :call

  @doc """
  Gives a `:dead` event another round of delivery: it becomes `:received` again with its
  attempts back to zero, and a new job is queued, in one transaction. Use it after the
  cause (an event-store that was down, a wrong token) has been fixed.

  Returns the event, or `{:error, :not_found}` / `{:error, :not_dead}`. A `:failed` event
  cannot be revived: the event-store refused it for good.
  """
  @spec requeue_dead_event(term()) :: {:ok, Event.t()} | {:error, :not_found | :not_dead}
  defdelegate requeue_dead_event(id), to: Event.RequeueDead, as: :call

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

  @doc """
  The inbox row of an event, by the (source, id) the client knows it by.

    * `{:ok, event}`
    * `{:error, :not_found}`
  """
  @spec get_event_by_key(String.t(), String.t()) :: {:ok, Event.t()} | {:error, :not_found}
  def get_event_by_key(source, event_id), do: Event.GetByKey.call(source, event_id)
end
