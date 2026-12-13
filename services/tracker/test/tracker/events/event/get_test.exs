defmodule Tracker.Events.Event.GetTest do
  use Tracker.DataCase, async: true

  import Tracker.InboxFixtures

  alias Tracker.Events

  @moduletag :capture_log

  defp stub_event_store(status, json) do
    Req.Test.stub(Tracker.EventStore, fn conn ->
      conn |> Plug.Conn.put_status(status) |> Req.Test.json(json)
    end)
  end

  defp not_found, do: %{"error" => %{"code" => "not_found", "message" => "no such event"}}

  test "an event in the event-store is stored, with its record" do
    stub_event_store(200, %{
      "id" => "01",
      "source" => "payment-service",
      "event" => "payment.completed"
    })

    assert {:ok, %{status: :stored, event: %{"id" => "01", "event" => "payment.completed"}}} =
             Events.get_event("payment-service", "01")
  end

  test "an event the event-store does not have yet is received, with no error" do
    event = create_event!()
    stub_event_store(404, not_found())

    assert {:ok, %{status: :received, inbox_event: row}} =
             Events.get_event("payment-service", event.event_id)

    assert row.id == event.id
    assert row.stored_at == nil
  end

  test "a failed event says it failed, and why" do
    event = create_event!() |> make_failed!()
    stub_event_store(404, not_found())

    assert {:ok, %{status: :failed, inbox_event: %{last_error: %{"code" => "payload_conflict"}}}} =
             Events.get_event("payment-service", event.event_id)
  end

  test "a dead event says it is dead, and why" do
    event = create_event!() |> make_dead!()
    stub_event_store(404, not_found())

    assert {:ok, %{status: :dead, inbox_event: %{last_error: %{"code" => "datomic_unavailable"}}}} =
             Events.get_event("payment-service", event.event_id)
  end

  test "an event nobody knows is not found" do
    stub_event_store(404, not_found())

    assert {:error, :not_found} = Events.get_event("payment-service", "01NOPE")
  end

  test "another service's pending event is not found: the inbox is looked up by the key's source" do
    event = create_event_from!("user-service")
    stub_event_store(404, not_found())

    assert {:error, :not_found} = Events.get_event("payment-service", event.event_id)
    assert {:ok, %{status: :received}} = Events.get_event("user-service", event.event_id)
  end

  test "when the event-store cannot answer, a pending event is not reported as received or missing" do
    event = create_event!()
    stub_event_store(503, %{"error" => %{"code" => "unavailable", "message" => "down"}})

    assert {:error, {:unavailable, %{"status" => 503}}} =
             Events.get_event("payment-service", event.event_id)
  end

  test "an inbox row that says stored while the event-store lacks it is a fault, not a 404" do
    event = create_event!()

    {:ok, _} =
      Tracker.Inbox.update_event_delivery(event.id, %{
        status: :stored,
        attempts: 1,
        stored_at: DateTime.utc_now()
      })

    stub_event_store(404, not_found())

    assert {:error, {:unavailable, %{"code" => "inconsistent_state"}}} =
             Events.get_event("payment-service", event.event_id)
  end
end
