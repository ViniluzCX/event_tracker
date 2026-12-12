defmodule TrackerWeb.ApiError do
  @moduledoc """
  The error body of the public API, the same shape the event-store uses:
  `{"error": {"code": ..., "message": ..., "details": {...}}}`.
  """
  import Plug.Conn

  @doc "Sends the error as JSON and halts the connection."
  @spec send_error(Plug.Conn.t(), Plug.Conn.status(), String.t(), String.t(), map()) ::
          Plug.Conn.t()
  def send_error(conn, status, code, message, details \\ %{}) do
    conn
    |> put_status(status)
    |> Phoenix.Controller.json(%{error: %{code: code, message: message, details: details}})
    |> halt()
  end

  @doc """
  `401`. The same answer for a missing, malformed, unknown or revoked key, so a
  caller learns nothing about which one it was.
  """
  @spec send_unauthorized(Plug.Conn.t()) :: Plug.Conn.t()
  def send_unauthorized(conn) do
    conn
    |> put_resp_header("www-authenticate", "Bearer")
    |> send_error(401, "unauthorized", "missing or invalid API key")
  end
end
