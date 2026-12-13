defmodule TrackerWeb.HttpMetricsTest do
  # The counters are global and other controller tests make the same requests, so this one
  # runs alone.
  use TrackerWeb.ConnCase, async: false

  import Tracker.MetricsHelper

  alias Tracker.Accounts

  @moduletag :capture_log

  setup do
    {:ok, _api_key, key} = Accounts.create_api_key("payment-service")

    Req.Test.stub(Tracker.EventStore, fn conn ->
      conn
      |> Plug.Conn.put_status(404)
      |> Req.Test.json(%{"error" => %{"code" => "not_found", "message" => "x"}})
    end)

    %{key: key}
  end

  test "a request is measured under its route template, not the path it was called with", %{
    conn: conn,
    key: key
  } do
    labels = %{route: "/api/v1/events/:id", method: "GET", status: "404"}
    before_count = value("tracker_http_request_duration_seconds_count", labels)

    conn
    |> put_req_header("authorization", "Bearer " <> key)
    |> get("/api/v1/events/01ABCDEFGHJKMNPQRSTVWXYZ99")

    assert value("tracker_http_request_duration_seconds_count", labels) == before_count + 1
    refute Tracker.Metrics.scrape() =~ "01ABCDEFGHJKMNPQRSTVWXYZ99"
  end

  test "every response is counted by status, including the refused ones", %{conn: conn} do
    before_401 = value("tracker_http_response_total", %{status: "401"})

    conn |> get("/api/v1/events")

    assert value("tracker_http_response_total", %{status: "401"}) == before_401 + 1
  end

  test "an API key never reaches the metrics", %{conn: conn, key: key} do
    conn |> put_req_header("authorization", "Bearer " <> key) |> get("/api/v1/events/x")

    refute Tracker.Metrics.scrape() =~ key
  end
end
