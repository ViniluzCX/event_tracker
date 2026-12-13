defmodule Tracker.MetricsTest do
  use ExUnit.Case, async: true

  import Tracker.MetricsHelper

  alias Tracker.Metrics

  test "a delivery result is counted by its result" do
    before_count = value("tracker_delivery_result_total", %{result: "retry"})
    other_before = value("tracker_delivery_result_total", %{result: "dead"})

    Metrics.record_delivery_result(:retry)

    assert value("tracker_delivery_result_total", %{result: "retry"}) == before_count + 1
    assert value("tracker_delivery_result_total", %{result: "dead"}) == other_before
  end

  test "a refusal is counted by its class, and only the two classes exist" do
    before_count = value("tracker_rate_limit_rejected_total", %{class: "read"})

    Metrics.record_rate_limited(:read)

    assert value("tracker_rate_limit_rejected_total", %{class: "read"}) == before_count + 1
    assert_raise FunctionClauseError, fn -> apply(Metrics, :record_rate_limited, [:admin]) end
  end

  test "only the four known results can be recorded" do
    for result <- [:stored, :retry, :failed, :dead],
        do: assert(:ok = Metrics.record_delivery_result(result))

    assert_raise FunctionClauseError, fn ->
      apply(Metrics, :record_delivery_result, [:exploded])
    end

    assert_raise FunctionClauseError, fn ->
      apply(Metrics, :record_delivery_result, ["stored"])
    end
  end

  test "the delivery lag goes into a histogram: count, sum and buckets" do
    count_before = value("tracker_delivery_lag_seconds_count")
    sum_before = value("tracker_delivery_lag_seconds_sum")
    le_1_before = value("tracker_delivery_lag_seconds_bucket", %{le: "1.0"})

    Metrics.record_delivery_lag(0.5)

    assert value("tracker_delivery_lag_seconds_count") == count_before + 1
    assert_in_delta value("tracker_delivery_lag_seconds_sum"), sum_before + 0.5, 0.001
    assert value("tracker_delivery_lag_seconds_bucket", %{le: "1.0"}) == le_1_before + 1
  end

  test "a negative lag (clock skew between the services) is recorded as zero" do
    sum_before = value("tracker_delivery_lag_seconds_sum")

    Metrics.record_delivery_lag(-3)

    assert_in_delta value("tracker_delivery_lag_seconds_sum"), sum_before, 0.001
  end

  test "the text has a type line for each metric and labels only from the fixed sets" do
    Metrics.record_delivery_result(:stored)
    Metrics.record_delivery_lag(0.1)

    text = Metrics.scrape()

    assert text =~ "# TYPE tracker_delivery_result_total counter"
    assert text =~ "# TYPE tracker_delivery_lag_seconds histogram"
    refute text =~ ~r/(source|event_id|inbox_id)=/
  end
end
