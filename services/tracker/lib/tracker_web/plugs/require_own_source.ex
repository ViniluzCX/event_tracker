defmodule TrackerWeb.Plugs.RequireOwnSource do
  @moduledoc """
  A client can only read its own events. If the request names a `source` filter, it must
  be the source of the API key; anything else is a `403`, not an empty answer, so a
  mistake is not mistaken for "no events".
  """
  alias TrackerWeb.ApiError

  def init(opts), do: opts

  def call(%{params: %{"source" => requested}, assigns: %{source: source}} = conn, _opts)
      when requested != source do
    ApiError.send_error(
      conn,
      403,
      "source_mismatch",
      "the source filter does not match the API key"
    )
  end

  def call(conn, _opts), do: conn
end
