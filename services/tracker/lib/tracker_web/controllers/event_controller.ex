defmodule TrackerWeb.EventController do
  @moduledoc false
  use TrackerWeb, :controller

  alias Tracker.Events
  alias Tracker.Inbox
  alias Tracker.Ingestion.EventParams

  action_fallback TrackerWeb.FallbackController

  plug TrackerWeb.Plugs.RequireOwnSource when action == :index

  def index(%{assigns: %{source: source}} = conn, params) do
    case Events.list_events(source, params) do
      {:ok, page} ->
        render(conn, :index, page: page)

      {:error, reason} ->
        {:error, reason}
    end
  end

  def show(%{assigns: %{source: source}} = conn, %{"id" => id}) do
    case Events.get_event(source, id) do
      {:ok, result} ->
        render(conn, :read, result: result)

      {:error, reason} ->
        {:error, reason}
    end
  end

  def create(%{assigns: %{source: source}} = conn, _params) do
    case EventParams.validate_and_normalize(event_body(conn), source) do
      {:ok, parsed_event} ->
        find_or_create_event(conn, parsed_event)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp find_or_create_event(conn, parsed_event) do
    case Inbox.find_or_create_event(parsed_event) do
      {:created, event} ->
        conn
        |> put_status(:accepted)
        |> render(:show, event: event, id_generated: parsed_event.id_generated)

      # Only an id sent by the client can be found again, so it was not generated.
      {:found, event} ->
        conn
        |> put_status(:ok)
        |> render(:show, event: event, id_generated: false)

      {:conflict, event} ->
        {:error, {:payload_conflict, event}}
    end
  end

  # Plug.Parsers wraps a JSON body that is not an object as %{"_json" => value}.
  defp event_body(%{body_params: %{"_json" => value}}), do: value
  defp event_body(%{body_params: body_params}), do: body_params
end
