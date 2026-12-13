defmodule TrackerWeb.TimelineController do
  @moduledoc false
  use TrackerWeb, :controller

  alias Tracker.Events

  action_fallback TrackerWeb.FallbackController

  plug TrackerWeb.Plugs.RequireOwnSource

  def show(%{assigns: %{source: source}} = conn, %{"type" => type, "id" => id} = params) do
    case Events.get_entity_timeline(source, type, id, params) do
      {:ok, page} ->
        render(conn, :show, page: page)

      {:error, reason} ->
        {:error, reason}
    end
  end
end
