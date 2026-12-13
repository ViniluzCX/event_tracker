defmodule Tracker.Events.Event.List do
  @moduledoc false

  alias Tracker.EventStore

  @allowed ~w(type from to limit cursor order)

  def call(source, params) do
    params
    |> Map.take(@allowed)
    |> Map.put("source", source)
    |> EventStore.list_events()
  end
end
