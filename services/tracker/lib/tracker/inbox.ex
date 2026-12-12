defmodule Tracker.Inbox do
  @moduledoc """
  Accepting events. An event counts as accepted only once it is in the inbox and its
  job is queued, and the two are written in one transaction: either both exist or
  neither does.
  """
  alias Ecto.Multi
  alias Tracker.Inbox.Event
  alias Tracker.Repo
  alias Tracker.Workers.StoreEvent

  @type result ::
          {:accepted, Event.t()}
          | {:duplicate, Event.t()}
          | {:conflict, Event.t()}

  @doc """
  Accepts a parsed event (the result of `Tracker.Ingestion.EventParams.parse/3`).

    * `{:accepted, entry}`: new. The row and its job were written together.
    * `{:duplicate, entry}`: already there with the same payload. Nothing was written;
      `entry` is the stored row, with its current status and original `received_at`.
    * `{:conflict, entry}`: the same (source, id) is there with a different payload.

  The unique index on (source, event_id) decides a race between identical requests:
  `ON CONFLICT DO NOTHING` inserts nothing when the event is already there, and the
  job is only queued when a row was actually inserted. A database failure raises.

  `received_at` is truncated to milliseconds, the precision the event-store keeps.
  """
  @spec insert_event_and_enqueue_job(map(), DateTime.t()) :: result()
  def insert_event_and_enqueue_job(
        %{event: event, payload_hash: payload_hash},
        received_at \\ DateTime.utc_now()
      ) do
    attrs = %{
      source: event["source"],
      event_id: event["id"],
      payload: event,
      payload_hash: payload_hash,
      received_at: DateTime.truncate(received_at, :millisecond)
    }

    {:ok, %{inbox: row}} =
      Multi.new()
      |> Multi.insert(:inbox, Event.changeset(attrs),
        on_conflict: :nothing,
        conflict_target: [:source, :event_id]
      )
      |> Multi.run(:job, &enqueue_store_event_job/2)
      |> Repo.transaction()

    # No id means nothing was inserted: the event was already there.
    if row.id, do: {:accepted, row}, else: compare_with_stored_event(attrs)
  end

  defp enqueue_store_event_job(_repo, %{inbox: %Event{id: nil}}), do: {:ok, nil}

  defp enqueue_store_event_job(_repo, %{inbox: %Event{id: id}}) do
    %{inbox_id: id} |> StoreEvent.new() |> Oban.insert()
  end

  defp compare_with_stored_event(%{
         source: source,
         event_id: event_id,
         payload_hash: payload_hash
       }) do
    existing = Repo.get_by!(Event, source: source, event_id: event_id)

    if existing.payload_hash == payload_hash,
      do: {:duplicate, existing},
      else: {:conflict, existing}
  end
end
