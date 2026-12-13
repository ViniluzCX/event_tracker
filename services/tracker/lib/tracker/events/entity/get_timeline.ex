defmodule Tracker.Events.Entity.GetTimeline do
  @moduledoc false

  alias Tracker.EventStore

  @allowed ~w(from to limit cursor order)

  def call(source, type, id, params) do
    params = params |> Map.take(@allowed) |> Map.put("source", source)

    EventStore.get_entity_timeline(type, id, params)
  end
end
