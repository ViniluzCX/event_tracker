defmodule Tracker.Events.Entity.GetState do
  @moduledoc false

  alias Tracker.EventStore

  @allowed ~w(at known_at)

  def call(source, type, id, params) do
    params = params |> Map.take(@allowed) |> Map.put("source", source)

    case EventStore.get_entity_state(type, id, params) do
      {:ok, state} ->
        {:ok, state}

      # No events for this entity (in that range) is not an unknown route or event: there is
      # simply no state to give.
      {:error, :not_found} ->
        {:error, :entity_not_found}

      {:error, _reason} = error ->
        error
    end
  end
end
