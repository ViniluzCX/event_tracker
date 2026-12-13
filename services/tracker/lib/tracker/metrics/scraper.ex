defmodule Tracker.Metrics.Scraper do
  @moduledoc false
  # Takes the scrapes one at a time. The Prometheus library works out a histogram inside the
  # process that scrapes: it takes the observations out of one table, then writes the
  # aggregate into another. Two scrapes at once can interleave, and the second reads the
  # aggregate before the first has written it, so that answer is missing the histogram or
  # counts too few. One scrape at a time cannot interleave. Recording events does not go
  # through here and never waits for a scrape.
  use GenServer

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def scrape(reporter), do: GenServer.call(__MODULE__, {:scrape, reporter})

  @impl GenServer
  def init(_opts), do: {:ok, %{}}

  @impl GenServer
  def handle_call({:scrape, reporter}, _from, state) do
    {:reply, TelemetryMetricsPrometheus.Core.scrape(reporter), state}
  end
end
