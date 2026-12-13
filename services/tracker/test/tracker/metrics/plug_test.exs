defmodule Tracker.Metrics.PlugTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias Tracker.Metrics

  defp request(method, path), do: method |> conn(path) |> Metrics.Plug.call(Metrics.Plug.init([]))

  test "GET /metrics answers the Prometheus text" do
    Metrics.record_delivery_result(:stored)

    conn = request(:get, "/metrics")

    assert conn.status == 200
    assert [content_type] = get_resp_header(conn, "content-type")
    assert content_type =~ "text/plain; version=0.0.4"
    assert conn.resp_body =~ "tracker_delivery_result_total"
  end

  test "nothing else is served on this port" do
    for {method, path} <- [
          get: "/",
          get: "/api/v1/events",
          get: "/metrics/extra",
          post: "/metrics"
        ] do
      assert request(method, path).status == 404
    end
  end

  test "the server is off in tests, so no port is taken" do
    config = Application.fetch_env!(:tracker, Tracker.Metrics)

    assert config[:server] == false
    assert config[:inbox_poll] == false
  end

  test "outside tests the port is 9568 and listens on loopback unless told otherwise" do
    config = Config.Reader.read!("config/config.exs", env: :dev)[:tracker][Tracker.Metrics]

    assert config[:port] == 9568
    assert config[:ip] == {127, 0, 0, 1}
  end
end
