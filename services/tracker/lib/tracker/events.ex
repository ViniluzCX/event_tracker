defmodule Tracker.Events do
  @moduledoc """
  Reading events back, for one service: every function takes the `source` of the API
  key and only ever returns that service's events. This is the only entry point.
  """

  def get_event(source, id), do: __MODULE__.Event.Get.call(source, id)

  def list_events(source, params), do: __MODULE__.Event.List.call(source, params)

  def get_entity_timeline(source, type, id, params),
    do: __MODULE__.Entity.GetTimeline.call(source, type, id, params)

  def get_entity_state(source, type, id, params),
    do: __MODULE__.Entity.GetState.call(source, type, id, params)
end
