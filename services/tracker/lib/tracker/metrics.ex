defmodule Tracker.Metrics do
  @moduledoc """
  What the tracker measures, in the Prometheus text format, served on its own port (not
  the public one) so only the internal network reaches it. This is the only entry point:
  the rest of the code records facts here and never calls telemetry directly.

  Labels are kept to a few fixed values (route template, method, status code, delivery
  result, inbox status). Never a source, an event id or a path with ids, which would
  grow without limit.
  """

  @reporter :tracker_prometheus
  @inbox_poll_ms 15_000

  @delivery_results [:stored, :retry, :failed, :dead]

  @doc """
  The processes to supervise: the reporter always, and the metrics server and inbox poller
  only on a node that serves HTTP (`mix phx.server`, a release). A Mix task or a console
  starts the application in a second VM next to the running server: it must not take the
  server's port, and it has no scrape to feed.
  """
  def child_specs do
    config = Application.get_env(:tracker, __MODULE__, [])

    reporter = [
      {TelemetryMetricsPrometheus.Core, metrics: __MODULE__.Definitions.all(), name: @reporter},
      {__MODULE__.Scraper, []}
    ]

    if serving_http?() do
      reporter ++ inbox_poller(config) ++ server(config)
    else
      reporter
    end
  end

  defp serving_http?, do: Phoenix.Endpoint.server?(:tracker, TrackerWeb.Endpoint)

  @doc "The metrics in the Prometheus text format."
  @spec scrape() :: String.t()
  def scrape, do: __MODULE__.Scraper.scrape(@reporter)

  @doc "One delivery attempt ended as `:stored`, `:retry`, `:failed` or `:dead`."
  @spec record_delivery_result(:stored | :retry | :failed | :dead) :: :ok
  def record_delivery_result(result) when result in @delivery_results do
    :telemetry.execute([:tracker, :delivery, :result], %{total: 1}, %{result: result})
  end

  @doc "A request was refused with a 429. Counted by class (`:write` or `:read`), not by source."
  @spec record_rate_limited(:write | :read) :: :ok
  def record_rate_limited(class) when class in [:write, :read] do
    :telemetry.execute([:tracker, :rate_limit, :rejected], %{total: 1}, %{class: class})
  end

  @doc "Seconds between an event being received and the event-store storing it."
  @spec record_delivery_lag(number()) :: :ok
  def record_delivery_lag(seconds) when is_number(seconds) do
    :telemetry.execute([:tracker, :delivery, :stored], %{lag: max(seconds, 0)}, %{})
  end

  @doc """
  Reads the inbox and publishes how many events wait in each state and how old the oldest
  waiting one is. The poller calls it every #{@inbox_poll_ms} ms, so the database is asked at
  that pace however often the metrics are scraped.
  """
  @spec measure_inbox() :: :ok
  def measure_inbox, do: __MODULE__.Inbox.Measure.call()

  defp inbox_poller(config) do
    if Keyword.get(config, :inbox_poll, true) do
      [
        {:telemetry_poller,
         name: :tracker_inbox_poller,
         period: @inbox_poll_ms,
         measurements: [{__MODULE__, :measure_inbox, []}]}
      ]
    else
      []
    end
  end

  defp server(config) do
    if Keyword.get(config, :server, true) do
      [
        {Bandit,
         plug: __MODULE__.Plug,
         scheme: :http,
         port: Keyword.fetch!(config, :port),
         ip: Keyword.fetch!(config, :ip),
         thousand_island_options: [num_acceptors: 2]}
      ]
    else
      []
    end
  end
end
