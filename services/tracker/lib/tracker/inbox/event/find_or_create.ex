defmodule Tracker.Inbox.Event.FindOrCreate do
  @moduledoc false
  alias Ecto.Multi
  alias Tracker.Inbox.Event
  alias Tracker.Repo
  alias Tracker.Workers.StoreEvent

  def call(%{event: event, payload_hash: payload_hash}, received_at) do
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
    if row.id, do: {:created, row}, else: compare_with_stored_event(attrs)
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
      do: {:found, existing},
      else: {:conflict, existing}
  end
end
