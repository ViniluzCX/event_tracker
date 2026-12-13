defmodule Tracker.Inbox.Event.GetTest do
  use Tracker.DataCase, async: true

  alias Tracker.Ingestion.EventParams
  alias Tracker.Inbox

  defp create_event! do
    {:ok, parsed} =
      EventParams.validate_and_normalize(
        %{
          "id" => "01J9Z3K8M2Q4R6T8V0WXYZ1234",
          "event" => "payment.completed",
          "entity" => %{"type" => "payment", "id" => "p1"},
          "timestamp" => "2026-12-12T10:30:00Z"
        },
        "payment-service"
      )

    {:created, event} = Inbox.find_or_create_event(parsed)
    event
  end

  describe "get_event/1" do
    test "returns the event with that id" do
      event = create_event!()

      assert {:ok, found} = Inbox.get_event(event.id)
      assert found.id == event.id
      assert found.source == "payment-service"
      assert found.status == :received
      assert found.payload == event.payload
    end

    test "returns events in any state" do
      event = create_event!()
      {:ok, _} = Inbox.update_event_delivery(event.id, %{status: :failed, attempts: 1})

      assert {:ok, %{status: :failed}} = Inbox.get_event(event.id)
    end

    test "an id that does not exist is not found" do
      assert Inbox.get_event(Ecto.UUID.generate()) == {:error, :not_found}
    end

    test "something that is not an id is not found, and does not raise" do
      for bad <- ["", "nope", "123", nil, 5, :id, ["x"], %{}] do
        assert Inbox.get_event(bad) == {:error, :not_found}, inspect(bad)
      end
    end
  end
end
