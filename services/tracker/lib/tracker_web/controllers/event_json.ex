defmodule TrackerWeb.EventJSON do
  @moduledoc false
  alias Tracker.Ingestion.EventParams

  def show(%{event: event, id_generated: id_generated}) do
    %{
      data: %{
        id: event.event_id,
        source: event.source,
        status: event.status,
        received_at: EventParams.format_instant_for_event_store(event.received_at),
        id_generated: id_generated
      }
    }
  end

  # The events as the event-store describes them, and the cursor it gave, untouched.
  def index(%{page: %{"items" => items, "next_cursor" => next_cursor}}) do
    %{items: items, next_cursor: next_cursor}
  end

  # One event wherever it is: stored (the whole record) or still on its way (what the
  # tracker knows: where it is, and why it stopped if it did).
  def read(%{result: %{status: :stored, event: event}}) do
    %{data: Map.put(event, "status", "stored")}
  end

  def read(%{result: %{status: status, inbox_event: inbox_event}}) do
    %{
      data:
        %{
          id: inbox_event.event_id,
          source: inbox_event.source,
          status: status,
          received_at: EventParams.format_instant_for_event_store(inbox_event.received_at),
          stored_at: nil
        }
        |> put_last_error(status, inbox_event.last_error)
    }
  end

  # Only an event that gave up says why; a received one that is being retried does not.
  defp put_last_error(data, status, last_error) when status in [:failed, :dead],
    do: Map.put(data, :last_error, last_error)

  defp put_last_error(data, _status, _last_error), do: data
end
