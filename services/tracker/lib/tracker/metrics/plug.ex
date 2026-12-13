defmodule Tracker.Metrics.Plug do
  @moduledoc false
  # Serves the metrics on their own port. It answers GET /metrics and nothing else, and
  # the port is not published outside the Compose network.
  use Plug.Router

  plug :match
  plug :dispatch

  get "/metrics" do
    conn
    |> put_resp_header("content-type", "text/plain; version=0.0.4; charset=utf-8")
    |> send_resp(200, Tracker.Metrics.scrape())
  end

  match _ do
    send_resp(conn, 404, "not found")
  end
end
