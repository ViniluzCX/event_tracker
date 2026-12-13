defmodule Tracker.EventStore do
  @moduledoc """
  The event-store service, reached over its internal HTTP API. This is the only entry
  point: callers use these functions and never the modules under
  `Tracker.EventStore.Event`.
  """
  def store_event(body, opts \\ []), do: __MODULE__.Event.Store.call(body, opts)

  def get_event(source, id, opts \\ []), do: __MODULE__.Event.Get.call(source, id, opts)

  def list_events(params, opts \\ []), do: __MODULE__.Event.List.call(params, opts)

  def get_entity_timeline(type, id, params, opts \\ []),
    do: __MODULE__.Entity.GetTimeline.call(type, id, params, opts)

  def get_entity_state(type, id, params, opts \\ []),
    do: __MODULE__.Entity.GetState.call(type, id, params, opts)
end
