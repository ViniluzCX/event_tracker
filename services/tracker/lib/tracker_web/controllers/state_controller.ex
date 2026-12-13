defmodule TrackerWeb.StateController do
  @moduledoc false
  use TrackerWeb, :controller

  alias Tracker.Events

  action_fallback TrackerWeb.FallbackController

  plug TrackerWeb.Plugs.RequireOwnSource

  def show(%{assigns: %{source: source}} = conn, %{"type" => type, "id" => id} = params) do
    case Events.get_entity_state(source, type, id, params) do
      {:ok, state} ->
        render(conn, :show, state: state, source: source)

      {:error, reason} ->
        {:error, reason}
    end
  end
end
