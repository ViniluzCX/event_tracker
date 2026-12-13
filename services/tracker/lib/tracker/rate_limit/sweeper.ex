defmodule Tracker.RateLimit.Sweeper do
  @moduledoc false
  # Owns the table of buckets and clears the ones that are full again, so the table holds
  # only the services that have called recently. Requests never go through this process.
  use GenServer

  @sweep_every_ms 60_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl GenServer
  def init(_opts) do
    :ets.new(Tracker.RateLimit.table(), [
      :named_table,
      :public,
      :set,
      read_concurrency: true,
      write_concurrency: true
    ])

    schedule_sweep()
    {:ok, %{}}
  end

  @impl GenServer
  def handle_info(:sweep, state) do
    Tracker.RateLimit.delete_full_buckets()
    schedule_sweep()
    {:noreply, state}
  end

  defp schedule_sweep, do: Process.send_after(self(), :sweep, @sweep_every_ms)
end
