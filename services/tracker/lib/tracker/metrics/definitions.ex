defmodule Tracker.Metrics.Definitions do
  @moduledoc false
  import Telemetry.Metrics

  # Seconds. A request is mostly one insert, a delivery lag is mostly a few seconds but
  # can be minutes or hours when the event-store was down.
  @request_buckets [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0]
  @lag_buckets [0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0, 30.0, 60.0, 300.0, 900.0, 3600.0]

  def all do
    [
      distribution("tracker.http.request.duration.seconds",
        event_name: [:phoenix, :router_dispatch, :stop],
        measurement: :duration,
        unit: {:native, :second},
        tags: [:route, :method, :status],
        tag_values: &route_tags/1,
        reporter_options: [buckets: @request_buckets],
        description: "Time to answer a request, by route template, method and status."
      ),
      counter("tracker.http.response.total",
        event_name: [:phoenix, :endpoint, :stop],
        tags: [:status],
        tag_values: &status_tag/1,
        description: "Responses by status, including requests that matched no route."
      ),
      counter("tracker.rate_limit.rejected.total",
        tags: [:class],
        description: "Requests refused with a 429, by class: write or read."
      ),
      counter("tracker.delivery.result.total",
        tags: [:result],
        description: "Delivery attempts by result: stored, retry, failed or dead."
      ),
      distribution("tracker.delivery.lag.seconds",
        event_name: [:tracker, :delivery, :stored],
        measurement: :lag,
        reporter_options: [buckets: @lag_buckets],
        description: "Seconds from an event being received to the event-store storing it."
      ),
      last_value("tracker.inbox.status.count",
        tags: [:status],
        description: "Events in the inbox waiting (received) or given up on (failed, dead)."
      ),
      last_value("tracker.inbox.oldest_received.age_seconds",
        description: "Age of the oldest received event still waiting, 0 if none."
      )
    ]
  end

  defp route_tags(%{route: route, conn: conn}) do
    %{route: route, method: conn.method, status: conn.status}
  end

  defp status_tag(%{conn: conn}), do: %{status: conn.status}
end
