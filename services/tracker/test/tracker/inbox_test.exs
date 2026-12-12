defmodule Tracker.InboxTest do
  use Tracker.DataCase, async: true
  use Oban.Testing, repo: Tracker.Repo

  alias Tracker.Ingestion.EventParams
  alias Tracker.Inbox
  alias Tracker.Inbox.Event
  alias Tracker.Workers.StoreEvent

  @ulid "01J9Z3K8M2Q4R6T8V0WXYZ1234"

  defp valid_parsed_event(overrides \\ %{}, source \\ "payment-service") do
    body =
      Map.merge(
        %{
          "id" => @ulid,
          "event" => "payment.completed",
          "entity" => %{"type" => "payment", "id" => "payment-123"},
          "timestamp" => "2026-12-12T10:30:00Z",
          "properties" => %{"amount" => 15_000}
        },
        overrides
      )

    {:ok, parsed} = EventParams.validate_and_normalize(body, source)
    parsed
  end

  defp enqueued_store_jobs, do: all_enqueued(worker: StoreEvent)

  describe "a new event" do
    test "is accepted: a row in the inbox and a queued job" do
      parsed = valid_parsed_event()

      assert {:accepted, row} = Inbox.insert_event_and_enqueue_job(parsed)

      assert row.status == :received
      assert row.attempts == 0
      assert row.source == "payment-service"
      assert row.event_id == @ulid
      assert row.payload == parsed.event
      assert row.payload_hash == parsed.payload_hash
      assert Repo.aggregate(Event, :count) == 1
    end

    test "queues exactly one job, carrying only the inbox id" do
      {:accepted, row} = Inbox.insert_event_and_enqueue_job(valid_parsed_event())

      assert [job] = enqueued_store_jobs()
      assert job.args == %{"inbox_id" => row.id}
      assert job.queue == "ingestion"
      assert job.state == "available"
      assert job.max_attempts == 10
      assert_enqueued(worker: StoreEvent, args: %{inbox_id: row.id})
    end

    test "the payload is stored as hashed, with the server-generated id when there was none" do
      {:ok, parsed} =
        EventParams.validate_and_normalize(
          %{
            "event" => "payment.completed",
            "entity" => %{"type" => "payment", "id" => "p1"},
            "timestamp" => "2026-12-12T10:30:00Z"
          },
          "payment-service"
        )

      {:accepted, row} = Inbox.insert_event_and_enqueue_job(parsed)

      assert parsed.id_generated
      assert row.event_id == parsed.event["id"]
      assert row.payload["id"] == row.event_id
      assert row.payload_hash == Tracker.Ingestion.Canonical.sha256_of_canonical_json(row.payload)
    end

    test "received_at is kept in milliseconds, as the event-store keeps it" do
      {:accepted, row} =
        Inbox.insert_event_and_enqueue_job(valid_parsed_event(), ~U[2026-12-12 10:30:02.456789Z])

      row = Repo.reload!(row)

      assert DateTime.compare(row.received_at, ~U[2026-12-12 10:30:02.456Z]) == :eq

      assert EventParams.format_instant_for_event_store(row.received_at) ==
               "2026-12-12T10:30:02.456Z"
    end

    test "received_at defaults to now" do
      before = DateTime.utc_now()
      {:accepted, row} = Inbox.insert_event_and_enqueue_job(valid_parsed_event())

      assert DateTime.diff(row.received_at, before, :millisecond) in -5..5_000
    end

    test "different events each get their own row and job" do
      {:accepted, a} =
        Inbox.insert_event_and_enqueue_job(
          valid_parsed_event(%{"id" => "01J9Z3K8M2Q4R6T8V0WXYZ0001"})
        )

      {:accepted, b} =
        Inbox.insert_event_and_enqueue_job(
          valid_parsed_event(%{"id" => "01J9Z3K8M2Q4R6T8V0WXYZ0002"})
        )

      assert a.id != b.id
      assert Repo.aggregate(Event, :count) == 2

      assert enqueued_store_jobs() |> Enum.map(& &1.args["inbox_id"]) |> Enum.sort() ==
               Enum.sort([a.id, b.id])
    end

    test "the same event id from another source is another event" do
      {:accepted, _} =
        Inbox.insert_event_and_enqueue_job(valid_parsed_event(%{}, "payment-service"))

      {:accepted, _} = Inbox.insert_event_and_enqueue_job(valid_parsed_event(%{}, "user-service"))

      assert Repo.aggregate(Event, :count) == 2
      assert length(enqueued_store_jobs()) == 2
    end
  end

  describe "the same event again" do
    test "is a duplicate: nothing new is written and the original row comes back" do
      {:accepted, first} =
        Inbox.insert_event_and_enqueue_job(valid_parsed_event(), ~U[2026-12-12 10:30:02.000Z])

      {:duplicate, again} =
        Inbox.insert_event_and_enqueue_job(valid_parsed_event(), ~U[2026-12-12 10:45:00.000Z])

      assert again.id == first.id
      assert Repo.aggregate(Event, :count) == 1
      assert length(enqueued_store_jobs()) == 1
    end

    test "keeps the original received_at, so a retry never moves it" do
      {:accepted, first} =
        Inbox.insert_event_and_enqueue_job(valid_parsed_event(), ~U[2026-12-12 10:30:02.000Z])

      {:duplicate, again} =
        Inbox.insert_event_and_enqueue_job(valid_parsed_event(), ~U[2026-12-12 11:00:00.000Z])

      assert DateTime.compare(again.received_at, first.received_at) == :eq
    end

    test "reports the row's current status" do
      {:accepted, first} = Inbox.insert_event_and_enqueue_job(valid_parsed_event())

      first
      |> Ecto.Changeset.change(status: :stored, stored_at: DateTime.utc_now())
      |> Repo.update!()

      assert {:duplicate, %{status: :stored}} =
               Inbox.insert_event_and_enqueue_job(valid_parsed_event())

      Repo.update_all(Event, set: [status: :dead, stored_at: nil])

      assert {:duplicate, %{status: :dead}} =
               Inbox.insert_event_and_enqueue_job(valid_parsed_event())
    end

    test "is recognized however the client wrote it" do
      {:accepted, _} =
        Inbox.insert_event_and_enqueue_job(
          valid_parsed_event(%{
            "timestamp" => "2026-12-12T10:30:00Z",
            "properties" => %{"a" => 1.0}
          })
        )

      assert {:duplicate, _} =
               Inbox.insert_event_and_enqueue_job(
                 valid_parsed_event(%{
                   "timestamp" => "2026-12-12T07:30:00-03:00",
                   "properties" => %{"a" => 1}
                 })
               )
    end
  end

  describe "the same id with another payload" do
    test "is a conflict, and the stored event is untouched" do
      {:accepted, first} = Inbox.insert_event_and_enqueue_job(valid_parsed_event())

      assert {:conflict, existing} =
               Inbox.insert_event_and_enqueue_job(
                 valid_parsed_event(%{"properties" => %{"amount" => 99}})
               )

      assert existing.id == first.id
      assert existing.payload_hash == first.payload_hash
      assert existing.payload["properties"] == %{"amount" => 15_000}
      assert Repo.aggregate(Event, :count) == 1
      assert length(enqueued_store_jobs()) == 1
    end

    test "a different timestamp alone is enough to be a conflict" do
      {:accepted, _} = Inbox.insert_event_and_enqueue_job(valid_parsed_event())

      assert {:conflict, _} =
               Inbox.insert_event_and_enqueue_job(
                 valid_parsed_event(%{"timestamp" => "2026-12-12T10:30:00.001Z"})
               )
    end
  end

  describe "atomicity: an accepted event always has its job" do
    test "if the job cannot be queued, the row is not kept either" do
      # DDL is transactional in Postgres, and rolled back with the test's own transaction.
      Repo.query!("ALTER TABLE oban_jobs RENAME TO oban_jobs_gone")

      assert_raise Postgrex.Error, ~r/oban_jobs/, fn ->
        Inbox.insert_event_and_enqueue_job(valid_parsed_event())
      end

      assert Repo.aggregate(Event, :count) == 0
    end

    test "after that failure the same event can still be accepted once the table is back" do
      Repo.query!("ALTER TABLE oban_jobs RENAME TO oban_jobs_gone")

      assert_raise Postgrex.Error, fn ->
        Inbox.insert_event_and_enqueue_job(valid_parsed_event())
      end

      assert Repo.aggregate(Event, :count) == 0

      Repo.query!("ALTER TABLE oban_jobs_gone RENAME TO oban_jobs")

      assert {:accepted, row} = Inbox.insert_event_and_enqueue_job(valid_parsed_event())
      assert [%{args: %{"inbox_id" => id}}] = enqueued_store_jobs()
      assert id == row.id
    end

    test "every row has exactly one job" do
      for n <- 1..5,
          do:
            Inbox.insert_event_and_enqueue_job(
              valid_parsed_event(%{"id" => "01J9Z3K8M2Q4R6T8V0WXYZ000#{n}"})
            )

      inbox_ids = Event |> Repo.all() |> Enum.map(& &1.id) |> Enum.sort()
      job_ids = enqueued_store_jobs() |> Enum.map(& &1.args["inbox_id"]) |> Enum.sort()

      assert inbox_ids == job_ids
    end
  end
end
