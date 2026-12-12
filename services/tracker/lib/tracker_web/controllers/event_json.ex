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
end
