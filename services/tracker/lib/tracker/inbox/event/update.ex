defmodule Tracker.Inbox.Event.Update do
  @moduledoc false
  import Ecto.Query

  alias Tracker.Inbox
  alias Tracker.Inbox.Event
  alias Tracker.Repo

  def call(id, attrs) do
    case Inbox.get_event(id) do
      {:ok, %Event{status: :received} = event} ->
        update_pending_event(event, attrs)

      {:ok, %Event{}} ->
        {:error, :not_pending}

      {:error, :not_found} = not_found ->
        not_found
    end
  end

  defp update_pending_event(event, attrs) do
    case Event.update_changeset(event, attrs) do
      %Ecto.Changeset{valid?: true, changes: changes} ->
        write_if_still_pending(event.id, changes)

      %Ecto.Changeset{} = invalid ->
        {:error, invalid}
    end
  end

  # Conditional on the status, in one statement: of two workers racing to finish the same
  # event only one writes, and a finished event is never overwritten.
  defp write_if_still_pending(id, changes) do
    updates = Keyword.put(Keyword.new(changes), :updated_at, DateTime.utc_now())
    query = from(e in Event, where: e.id == ^id and e.status == :received)

    case Repo.update_all(query, set: updates) do
      {1, _rows} ->
        Inbox.get_event(id)

      {0, _rows} ->
        {:error, :not_pending}
    end
  end
end
