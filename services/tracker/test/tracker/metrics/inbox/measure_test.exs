defmodule Tracker.Metrics.Inbox.MeasureTest do
  # The gauges are global, so these tests cannot run next to each other.
  use Tracker.DataCase, async: false

  import Tracker.InboxFixtures
  import Tracker.MetricsHelper

  alias Tracker.Metrics

  defp count(status), do: value("tracker_inbox_status_count", %{status: status})

  test "counts the events waiting, given up on and dead, in the database" do
    Metrics.measure_inbox()
    base = %{received: count("received"), failed: count("failed"), dead: count("dead")}

    create_event!()
    create_event!()
    create_event!() |> make_failed!()
    create_event!() |> make_dead!()
    create_event!() |> make_dead!()
    create_event!() |> make_dead!()

    Metrics.measure_inbox()

    # Events still waiting are those not failed or dead: 2 new ones, plus the earlier base.
    assert count("received") >= 2
    assert count("failed") == 1
    assert count("dead") == 3
    assert base.failed == 0 and base.dead == 0
  end

  test "a stored event is in none of the counts" do
    event = create_event!()

    {:ok, _} =
      Tracker.Inbox.update_event_delivery(event.id, %{
        status: :stored,
        attempts: 1,
        stored_at: DateTime.utc_now()
      })

    Metrics.measure_inbox()

    assert count("received") == 0
  end

  test "the age is that of the oldest received event" do
    create_event!() |> make_older!(10)
    create_event!() |> make_older!(2)

    Metrics.measure_inbox()

    age = value("tracker_inbox_oldest_received_age_seconds")
    assert age >= 600 and age < 660
  end

  test "a dead event, however old, is not the oldest one waiting" do
    dead = create_event!()
    make_older!(dead, 1000)
    make_dead!(dead)
    create_event!() |> make_older!(5)

    Metrics.measure_inbox()

    age = value("tracker_inbox_oldest_received_age_seconds")
    assert age >= 300 and age < 360
  end

  test "with nothing waiting the age is zero, not missing" do
    Metrics.measure_inbox()

    assert value("tracker_inbox_oldest_received_age_seconds") == 0
  end

  test "a database that cannot be read does not raise: the poller would drop the measurement" do
    Ecto.Adapters.SQL.query!(Tracker.Repo, "ALTER TABLE events_inbox RENAME TO events_inbox_gone")

    try do
      assert :ok = capture_log_call()
    after
      Ecto.Adapters.SQL.query!(
        Tracker.Repo,
        "ALTER TABLE events_inbox_gone RENAME TO events_inbox"
      )
    end
  end

  defp capture_log_call do
    ExUnit.CaptureLog.capture_log(fn -> send(self(), {:result, Metrics.measure_inbox()}) end)
    assert_received {:result, result}
    result
  end
end
