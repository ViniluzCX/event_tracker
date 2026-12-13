defmodule TrackerWeb.FallbackController do
  @moduledoc false
  use TrackerWeb, :controller

  require Logger

  alias TrackerWeb.ApiError

  def call(conn, {:error, :source_mismatch}) do
    ApiError.send_error(
      conn,
      403,
      "source_mismatch",
      "the source in the body does not match the API key"
    )
  end

  def call(conn, {:error, {:invalid, fields}}) do
    ApiError.send_error(conn, 422, "invalid_event", "body does not match the contract", %{
      fields: fields
    })
  end

  def call(conn, {:error, {:payload_conflict, event}}) do
    ApiError.send_error(
      conn,
      409,
      "payload_conflict",
      "an event with this id was already received with a different payload",
      %{id: event.event_id}
    )
  end

  def call(conn, {:error, :not_found}) do
    ApiError.send_error(conn, 404, "not_found", "no such event")
  end

  def call(conn, {:error, :entity_not_found}) do
    ApiError.send_error(conn, 404, "not_found", "no events for this entity")
  end

  def call(conn, {:error, {:too_many_events, details}}) do
    ApiError.send_error(
      conn,
      422,
      "too_many_events",
      "the entity has more events than a state can be worked out from",
      Map.take(details, ["limit", "found"])
    )
  end

  def call(conn, {:error, {:invalid_query, fields}}) do
    ApiError.send_error(conn, 422, "invalid_query", "the query is not valid", %{fields: fields})
  end

  # What went wrong is logged (code and status only); the client is only told to try later.
  def call(conn, {:error, {:unavailable, error}}) do
    Logger.warning(
      "events cannot be read: #{error["code"]} (event-store status #{error["status"] || "none"})"
    )

    ApiError.send_error(
      conn,
      503,
      "service_unavailable",
      "events cannot be read right now, try again later"
    )
  end
end
