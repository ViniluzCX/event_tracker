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
    with [header] <- get_req_header(conn, "authorization"),
         [_, key] <- Regex.run(~r/\ABearer\s+(\S+)\z/i, header),
         {:ok, api_key} <- Accounts.authenticate_api_key(key) do
      conn
      |> assign(:api_key, api_key)
      |> assign(:source, api_key.source)
    else
      _ -> ApiError.send_unauthorized(conn)
    end
  end
end
