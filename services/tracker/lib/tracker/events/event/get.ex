defmodule Tracker.Events.Event.Get do
  @moduledoc false

  alias Tracker.EventStore
  alias Tracker.Inbox

  def call(source, id) do
    case EventStore.get_event(source, id) do
      {:ok, record} ->
        {:ok, %{status: :stored, event: record}}

      {:error, :not_found} ->
        find_in_inbox(source, id)

      {:error, {:unavailable, _error}} = unavailable ->
        unavailable
    end
  end

  # The event-store does not have it. If the inbox does, the event was accepted and is on
  # its way (or gave up on the way); the client is told where it is.
  defp find_in_inbox(source, id) do
    case Inbox.get_event_by_key(source, id) do
      {:ok, %{status: :stored}} ->
        # The inbox says it was stored and the event-store says it is not there. That
        # should not happen; it is reported as a fault, not as a missing event.
        {:error,
         {:unavailable, %{"code" => "inconsistent_state", "message" => "stored event not found"}}}

      {:ok, inbox_event} ->
        {:ok, %{status: inbox_event.status, inbox_event: inbox_event}}

      {:error, :not_found} ->
        {:error, :not_found}
    end
  end
end
