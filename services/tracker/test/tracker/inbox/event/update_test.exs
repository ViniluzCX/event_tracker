defmodule Tracker.Inbox.Event.UpdateTest do
  use Tracker.DataCase, async: true

  alias Tracker.Ingestion.EventParams
  alias Tracker.Inbox

  @stored_at ~U[2026-12-12 10:30:07.123Z]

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

  describe "update_event_delivery/2" do
    test "a retry keeps the event received and records the attempt and its error" do
      event = create_event!()
      error = %{"code" => "transport_error", "message" => "connection refused"}

      assert {:ok, updated} =
               Inbox.update_event_delivery(event.id, %{
                 status: :received,
                 attempts: 1,
                 last_error: error
               })

      assert updated.status == :received
      assert updated.attempts == 1
      assert updated.last_error == error
      assert updated.stored_at == nil
    end

    test "a later retry replaces the error and counts up" do
      event = create_event!()

      {:ok, _} =
        Inbox.update_event_delivery(event.id, %{
          status: :received,
          attempts: 1,
          last_error: %{"code" => "a"}
        })

      {:ok, updated} =
        Inbox.update_event_delivery(event.id, %{
          status: :received,
          attempts: 2,
          last_error: %{"code" => "b"}
        })

      assert updated.attempts == 2
      assert updated.last_error == %{"code" => "b"}
    end

    test "stored records when the event-store stored it" do
      event = create_event!()

      assert {:ok, updated} =
               Inbox.update_event_delivery(event.id, %{
                 status: :stored,
                 attempts: 3,
                 stored_at: @stored_at
               })

      assert updated.status == :stored
      assert updated.attempts == 3
      assert DateTime.compare(updated.stored_at, @stored_at) == :eq
    end

    test "failed and dead keep the error that ended the delivery" do
      for status <- [:failed, :dead] do
        {:created, event} =
          Inbox.find_or_create_event(
            elem(
              EventParams.validate_and_normalize(
                %{
                  "event" => "payment.completed",
                  "entity" => %{"type" => "payment", "id" => "p-#{status}"},
                  "timestamp" => "2026-12-12T10:30:00Z"
                },
                "payment-service"
              ),
              1
            )
          )

        error = %{"status" => 422, "code" => "invalid_event"}

        assert {:ok, updated} =
                 Inbox.update_event_delivery(event.id, %{
                   status: status,
                   attempts: 1,
                   last_error: error
                 })

        assert updated.status == status
        assert updated.last_error == error
        assert updated.stored_at == nil
      end
    end

    test "returns the event as it is now and moves updated_at" do
      event = create_event!()
      Process.sleep(3)

      {:ok, updated} = Inbox.update_event_delivery(event.id, %{status: :received, attempts: 1})

      assert DateTime.compare(updated.updated_at, event.updated_at) == :gt
      assert updated.id == event.id
    end

    test "never touches the identity or the payload" do
      event = create_event!()

      {:ok, updated} =
        Inbox.update_event_delivery(event.id, %{
          status: :received,
          attempts: 1,
          source: "someone-else",
          event_id: "other",
          payload: %{"hacked" => true},
          payload_hash: "sha256:" <> String.duplicate("f", 64),
          received_at: ~U[2000-01-01 00:00:00Z]
        })

      assert updated.source == event.source
      assert updated.event_id == event.event_id
      assert updated.payload == event.payload
      assert updated.payload_hash == event.payload_hash
      assert DateTime.compare(updated.received_at, event.received_at) == :eq
    end
  end

  describe "an event that is no longer received is final" do
    for final <- [:stored, :failed, :dead] do
      test "#{final} cannot be changed again" do
        event = create_event!()
        stored_at = if unquote(final) == :stored, do: @stored_at

        {:ok, final_event} =
          Inbox.update_event_delivery(event.id, %{
            status: unquote(final),
            attempts: 1,
            stored_at: stored_at
          })

        for attrs <- [
              %{status: :received, attempts: 9},
              %{status: :failed, attempts: 9, last_error: %{"code" => "late"}},
              %{status: :stored, attempts: 9, stored_at: @stored_at}
            ] do
          assert Inbox.update_event_delivery(event.id, attrs) == {:error, :not_pending}
        end

        assert {:ok, still} = Inbox.get_event(event.id)
        assert still.status == unquote(final)
        assert still.attempts == 1
        assert still.last_error == final_event.last_error
      end
    end
  end

  describe "invalid values" do
    test "stored needs the instant it was stored" do
      event = create_event!()

      assert {:error, changeset} =
               Inbox.update_event_delivery(event.id, %{status: :stored, attempts: 1})

      assert %{stored_at: ["is required when the status is stored"]} = errors_on(changeset)
    end

    test "only stored may have a stored_at" do
      event = create_event!()

      for status <- [:received, :failed, :dead] do
        assert {:error, changeset} =
                 Inbox.update_event_delivery(event.id, %{
                   status: status,
                   attempts: 1,
                   stored_at: @stored_at
                 })

        assert %{stored_at: ["must be empty unless the status is stored"]} = errors_on(changeset)
      end
    end

    test "attempts cannot be negative, and status and attempts are required" do
      event = create_event!()

      assert {:error, negative} =
               Inbox.update_event_delivery(event.id, %{status: :received, attempts: -1})

      assert %{attempts: [_]} = errors_on(negative)

      assert {:error, missing} = Inbox.update_event_delivery(event.id, %{})
      assert %{status: _, attempts: _} = errors_on(missing)
    end

    test "an unknown status is refused" do
      event = create_event!()

      assert {:error, changeset} =
               Inbox.update_event_delivery(event.id, %{status: "done", attempts: 1})

      assert %{status: ["is invalid"]} = errors_on(changeset)
    end

    test "last_error must be a map" do
      event = create_event!()

      assert {:error, changeset} =
               Inbox.update_event_delivery(event.id, %{
                 status: :received,
                 attempts: 1,
                 last_error: "boom"
               })

      assert %{last_error: ["is invalid"]} = errors_on(changeset)
    end

    test "nothing is written when the values are invalid" do
      event = create_event!()

      {:error, _} = Inbox.update_event_delivery(event.id, %{status: :stored, attempts: 7})

      assert {:ok, %{status: :received, attempts: 0}} = Inbox.get_event(event.id)
    end
  end

  describe "an event that does not exist" do
    test "is not found" do
      assert Inbox.update_event_delivery(Ecto.UUID.generate(), %{status: :received, attempts: 1}) ==
               {:error, :not_found}
    end

    test "and neither is something that is not an id" do
      for bad <- ["", "nope", nil, 5] do
        assert Inbox.update_event_delivery(bad, %{status: :received, attempts: 1}) ==
                 {:error, :not_found}
      end
    end
  end
end
