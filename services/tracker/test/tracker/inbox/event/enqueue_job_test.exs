defmodule Tracker.Inbox.Event.EnqueueJobTest do
  use Tracker.DataCase, async: true

  import Tracker.InboxFixtures

  alias Tracker.Inbox

  describe "enqueue_store_job/1" do
    test "queues a job for a received event that has none" do
      event = create_event!()
      delete_jobs!(event)

      assert Inbox.enqueue_store_job(event.id) == {:ok, :enqueued}

      assert [job] = jobs_of(event)
      assert job.args == %{"inbox_id" => event.id}
      assert job.state == "available"
      assert job.queue == "ingestion"
    end

    test "queues nothing when a job is already waiting: the one made with the event" do
      event = create_event!()

      assert Inbox.enqueue_store_job(event.id) == {:ok, :already_queued}
      assert length(jobs_of(event)) == 1
    end

    for state <- ~w(available scheduled executing retryable) do
      test "a #{state} job counts as active" do
        event = create_event!()
        set_job_state!(event, unquote(state))

        assert Inbox.enqueue_store_job(event.id) == {:ok, :already_queued}
        assert length(jobs_of(event)) == 1
      end
    end

    for state <- ~w(completed cancelled discarded) do
      test "a #{state} job does not count: the event is stuck, so a new job is queued" do
        event = create_event!()
        set_job_state!(event, unquote(state))

        assert Inbox.enqueue_store_job(event.id) == {:ok, :enqueued}

        assert jobs_of(event) |> Enum.map(& &1.state) |> Enum.sort() ==
                 Enum.sort([unquote(state), "available"])
      end
    end

    test "asking twice queues one job" do
      event = create_event!()
      delete_jobs!(event)

      assert Inbox.enqueue_store_job(event.id) == {:ok, :enqueued}
      assert Inbox.enqueue_store_job(event.id) == {:ok, :already_queued}
      assert length(jobs_of(event)) == 1
    end

    test "only the event's own job counts, not another event's" do
      event = create_event!()
      other = create_event!(%{"entity" => %{"type" => "payment", "id" => "other"}})
      delete_jobs!(event)

      assert Inbox.enqueue_store_job(event.id) == {:ok, :enqueued}
      assert length(jobs_of(other)) == 1
    end

    test "an event that is not received is left alone" do
      for {status, stored_at} <- [{:stored, DateTime.utc_now()}, {:failed, nil}, {:dead, nil}] do
        event = create_event!()

        {:ok, _} =
          Inbox.update_event_delivery(event.id, %{
            status: status,
            attempts: 1,
            stored_at: stored_at
          })

        delete_jobs!(event)

        assert Inbox.enqueue_store_job(event.id) == {:error, :not_pending}, "#{status}"
        assert jobs_of(event) == []
      end
    end

    test "an unknown event is not found, and so is something that is not an id" do
      for id <- [Ecto.UUID.generate(), "nope", nil, 5] do
        assert Inbox.enqueue_store_job(id) == {:error, :not_found}
      end
    end
  end
end
