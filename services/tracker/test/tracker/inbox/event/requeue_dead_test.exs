defmodule Tracker.Inbox.Event.RequeueDeadTest do
  # Not async: the atomicity test renames oban_jobs, which holds an exclusive lock on the
  # table until the test ends, and other tests inserting jobs would wait on it.
  use Tracker.DataCase, async: false
  use Oban.Testing, repo: Tracker.Repo

  import Tracker.InboxFixtures

  alias Tracker.Inbox
  alias Tracker.Workers.StoreEvent

  defp dead_event!(overrides \\ %{}) do
    event = create_event!(overrides)
    delete_jobs!(event)
    make_dead!(event)
  end

  describe "requeue_dead_event/1" do
    test "makes the event received again, with no attempts, and queues a job" do
      event = dead_event!()

      assert {:ok, revived} = Inbox.requeue_dead_event(event.id)

      assert revived.id == event.id
      assert revived.status == :received
      assert revived.attempts == 0
      assert [%{state: "available", args: %{"inbox_id" => id}}] = jobs_of(event)
      assert id == event.id
    end

    test "keeps the error that killed it, as a record, until a delivery clears it" do
      event = dead_event!()

      {:ok, revived} = Inbox.requeue_dead_event(event.id)

      assert revived.last_error["code"] == "datomic_unavailable"
    end

    test "does not touch the payload, the hash or when it was received" do
      event = dead_event!()

      {:ok, revived} = Inbox.requeue_dead_event(event.id)

      assert revived.payload == event.payload
      assert revived.payload_hash == event.payload_hash
      assert DateTime.compare(revived.received_at, event.received_at) == :eq
    end

    test "only a dead event can be revived" do
      for {status, stored_at} <- [{:received, nil}, {:stored, DateTime.utc_now()}, {:failed, nil}] do
        event = create_event!()

        unless status == :received do
          {:ok, _} =
            Inbox.update_event_delivery(event.id, %{
              status: status,
              attempts: 1,
              stored_at: stored_at
            })
        end

        before_jobs = length(jobs_of(event))

        assert Inbox.requeue_dead_event(event.id) == {:error, :not_dead}, "#{status}"
        assert length(jobs_of(event)) == before_jobs
        assert {:ok, %{status: ^status}} = Inbox.get_event(event.id)
      end
    end

    test "reviving twice queues one job: the second finds it already received" do
      event = dead_event!()

      assert {:ok, _} = Inbox.requeue_dead_event(event.id)
      assert Inbox.requeue_dead_event(event.id) == {:error, :not_dead}
      assert length(jobs_of(event)) == 1
    end

    test "an unknown event is not found, and so is something that is not an id" do
      for id <- [Ecto.UUID.generate(), "nope", nil, 5] do
        assert Inbox.requeue_dead_event(id) == {:error, :not_found}
      end
    end

    test "the revived event is delivered like any other" do
      event = dead_event!()
      {:ok, _} = Inbox.requeue_dead_event(event.id)

      Req.Test.stub(Tracker.EventStore, fn conn ->
        conn
        |> Plug.Conn.put_status(201)
        |> Req.Test.json(%{
          "status" => "created",
          "event" => %{"key" => "k", "stored_at" => "2026-12-12T10:30:07.123Z"}
        })
      end)

      assert %{success: 1} = Oban.drain_queue(queue: :ingestion)

      assert {:ok, stored} = Inbox.get_event(event.id)
      assert stored.status == :stored
      assert stored.attempts == 1
      assert stored.last_error == nil
    end

    test "if the job cannot be queued the event stays dead: status and job go together" do
      event = dead_event!()
      Repo.query!("ALTER TABLE oban_jobs RENAME TO oban_jobs_gone")

      assert_raise Postgrex.Error, ~r/oban_jobs/, fn -> Inbox.requeue_dead_event(event.id) end

      assert {:ok, %{status: :dead, attempts: 10}} = Inbox.get_event(event.id)
    end

    test "the job it queues is the delivery worker's" do
      event = dead_event!()
      {:ok, _} = Inbox.requeue_dead_event(event.id)

      assert_enqueued(worker: StoreEvent, args: %{inbox_id: event.id})
    end
  end
end
