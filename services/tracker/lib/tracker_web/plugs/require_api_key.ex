defmodule TrackerWeb.Plugs.RequireApiKey do
  @moduledoc """
  Requires `Authorization: Bearer <API key>`. On success it assigns `:api_key` and
  `:source`; the source of every event comes from here, never from the request body.
  Any failure is a `401` that does not say why.
  """
  import Plug.Conn

  alias Tracker.Accounts
  alias TrackerWeb.ApiError

  def init(opts), do: opts

  def call(conn, _opts) do
    # Exactly one Authorization header: with two, which one is meant is ambiguous.
    case get_req_header(conn, "authorization") do
      [header] ->
        authenticate_authorization_header(conn, header)

      _missing_or_several ->
        ApiError.send_unauthorized(conn)
    end
  end

  defp authenticate_authorization_header(conn, header) do
    case Regex.run(~r/\ABearer\s+(\S+)\z/i, header) do
      [_, key] ->
        authenticate_key(conn, key)

      nil ->
        ApiError.send_unauthorized(conn)
    end
  end

  defp authenticate_key(conn, key) do
    case Accounts.authenticate_api_key(key) do
      {:ok, api_key} ->
        conn |> assign(:api_key, api_key) |> assign(:source, api_key.source)

      :error ->
        ApiError.send_unauthorized(conn)
    end
  end
end
