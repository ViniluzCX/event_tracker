defmodule TrackerWeb.FallbackController do
  @moduledoc false
  use TrackerWeb, :controller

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
end
