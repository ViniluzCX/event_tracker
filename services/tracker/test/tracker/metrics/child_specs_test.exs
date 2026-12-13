defmodule Tracker.Metrics.ChildSpecsTest do
  # Changes application configuration, which is global.
  use ExUnit.Case, async: false

  alias Tracker.Metrics

  setup do
    metrics = Application.get_env(:tracker, Tracker.Metrics)
    endpoint = Application.get_env(:tracker, TrackerWeb.Endpoint)

    on_exit(fn ->
      Application.put_env(:tracker, Tracker.Metrics, metrics)
      Application.put_env(:tracker, TrackerWeb.Endpoint, endpoint)
    end)

    Application.put_env(:tracker, Tracker.Metrics, port: 9568, ip: {127, 0, 0, 1})
    :ok
  end

  defp serve_http(serve?) do
    endpoint = Application.get_env(:tracker, TrackerWeb.Endpoint)
    Application.put_env(:tracker, TrackerWeb.Endpoint, Keyword.put(endpoint, :server, serve?))
  end

  defp kinds(specs), do: Enum.map(specs, fn {module, _opts} -> module end)

  test "a node that serves HTTP also serves the metrics and reads the inbox" do
    serve_http(true)

    assert kinds(Metrics.child_specs()) == [
             TelemetryMetricsPrometheus.Core,
             Tracker.Metrics.Scraper,
             :telemetry_poller,
             Bandit
           ]
  end

  test "a Mix task or a console takes no port and starts no poller, only the reporter and its scraper" do
    serve_http(false)

    assert kinds(Metrics.child_specs()) == [
             TelemetryMetricsPrometheus.Core,
             Tracker.Metrics.Scraper
           ]
  end

  test "the server and the poller can each be switched off by configuration" do
    serve_http(true)
    Application.put_env(:tracker, Tracker.Metrics, port: 9568, ip: {127, 0, 0, 1}, server: false)

    assert kinds(Metrics.child_specs()) == [
             TelemetryMetricsPrometheus.Core,
             Tracker.Metrics.Scraper,
             :telemetry_poller
           ]

    Application.put_env(:tracker, Tracker.Metrics,
      port: 9568,
      ip: {127, 0, 0, 1},
      inbox_poll: false
    )

    assert kinds(Metrics.child_specs()) == [
             TelemetryMetricsPrometheus.Core,
             Tracker.Metrics.Scraper,
             Bandit
           ]
  end

  test "the server listens where the configuration says" do
    serve_http(true)
    Application.put_env(:tracker, Tracker.Metrics, port: 9999, ip: {0, 0, 0, 0})

    {Bandit, opts} = Metrics.child_specs() |> List.last()

    assert opts[:port] == 9999
    assert opts[:ip] == {0, 0, 0, 0}
    assert opts[:plug] == Tracker.Metrics.Plug
  end
end
