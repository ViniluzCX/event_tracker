defmodule Tracker.Workers.StoreEventMetricsTest do
  # The counters are global. Other tests deliver events too, so this one runs alone, and
  # can compare all of the counters before and after.
  use Tracker.DataCase, async: false
  use Oban.Testing, repo: Tracker.Repo

  import Tracker.InboxFixtures
  import Tracker.MetricsHelper

  alias Tracker.Workers.StoreEvent

  @moduletag :capture_log

  defp stub_answer(status, json) do
    Req.Test.stub(Tracker.EventStore, fn conn ->
      conn |> Plug.Conn.put_status(status) |> Req.Test.json(json)
    end)
  end

  defp stub_stored do
    stub_answer(201, %{
      "status" => "created",
      "event" => %{"key" => "k", "stored_at" => DateTime.to_iso8601(DateTime.utc_now())}
    })
  end

  defp results,
    do:
      Map.new(
        ~w(stored retry failed dead),
        &{&1, value("tracker_delivery_result_total", %{result: &1})}
      )

  defp run(event, opts \\ []), do: perform_job(StoreEvent, %{inbox_id: event.id}, opts)

  test "a stored event counts as stored and records its lag" do
    event = create_event!() |> tap(&make_older!(&1, 1))
    stub_stored()
    before_results = results()
    lag_count = value("tracker_delivery_lag_seconds_count")
    lag_sum = value("tracker_delivery_lag_seconds_sum")

    assert :ok = run(event)

    assert results() == %{before_results | "stored" => before_results["stored"] + 1}
    assert value("tracker_delivery_lag_seconds_count") == lag_count + 1
    assert value("tracker_delivery_lag_seconds_sum") - lag_sum >= 59
  end

  test "an attempt that will be retried counts as retry, and records no lag" do
    event = create_event!()
    stub_answer(503, %{"error" => %{"code" => "datomic_unavailable", "message" => "down"}})
    before_results = results()
    lag_count = value("tracker_delivery_lag_seconds_count")

    assert {:error, _} = run(event)

    assert results() == %{before_results | "retry" => before_results["retry"] + 1}
    assert value("tracker_delivery_lag_seconds_count") == lag_count
  end

  test "an event the event-store refuses counts as failed" do
    event = create_event!()
    stub_answer(409, %{"error" => %{"code" => "payload_conflict", "message" => "other payload"}})
    before_results = results()

    assert {:cancel, _} = run(event)

    assert results() == %{before_results | "failed" => before_results["failed"] + 1}
  end

  test "an event on its last attempt counts as dead" do
    event = create_event!()
    stub_answer(503, %{"error" => %{"code" => "datomic_unavailable", "message" => "down"}})
    before_results = results()

    assert {:cancel, _} = run(event, attempt: 10)

    assert results() == %{before_results | "dead" => before_results["dead"] + 1}
  end

  test "nothing is counted when another worker finished the event during the delivery" do
    event = create_event!()
    before_results = results()
    lag_count = value("tracker_delivery_lag_seconds_count")

    # The event-store answers, but meanwhile someone else has already stored the event.
    Req.Test.stub(Tracker.EventStore, fn conn ->
      {:ok, _} =
        Tracker.Inbox.update_event_delivery(event.id, %{
          status: :stored,
          attempts: 1,
          stored_at: DateTime.utc_now()
        })

      conn
      |> Plug.Conn.put_status(201)
      |> Req.Test.json(%{
        "status" => "created",
        "event" => %{"key" => "k", "stored_at" => DateTime.to_iso8601(DateTime.utc_now())}
      })
    end)

    assert :ok = run(event)

    assert results() == before_results
    assert value("tracker_delivery_lag_seconds_count") == lag_count
  end

  test "nothing is counted when the event was already finished" do
    event = create_event!() |> make_dead!()
    before_results = results()

    assert {:cancel, _} = run(event)

    assert results() == before_results
  end
end
