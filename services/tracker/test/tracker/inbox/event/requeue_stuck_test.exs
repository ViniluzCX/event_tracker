defmodule Tracker.Inbox.Event.RequeueStuckTest do
  use Tracker.DataCase, async: true

  import Tracker.InboxFixtures

  alias Tracker.Inbox

  defp lost_event!(overrides \\ %{}, minutes_old \\ 10) do
    event = create_event!(overrides)
    make_older!(event, minutes_old)
    delete_jobs!(event)
    event
  end

  describe "requeue_stuck_events/1" do
    test "queues a job for every stuck event and says which" do
      first = lost_event!(%{"entity" => %{"type" => "payment", "id" => "a"}})
      second = lost_event!(%{"entity" => %{"type" => "payment", "id" => "b"}})

      stats = Inbox.requeue_stuck_events()

      assert stats.found == 2
      assert Enum.sort(stats.enqueued) == Enum.sort([first.id, second.id])
      assert stats.already_queued == 0
      assert stats.no_longer_pending == 0
      assert [%{state: "available"}] = jobs_of(first)
      assert [%{state: "available"}] = jobs_of(second)
    end

    test "queues exactly one job per event, with the inbox id" do
      event = lost_event!()

      Inbox.requeue_stuck_events()

      assert [job] = jobs_of(event)
      assert job.args == %{"inbox_id" => event.id}
      assert job.queue == "ingestion"
    end

    test "does nothing when nothing is stuck" do
      create_event!()

      assert Inbox.requeue_stuck_events() == %{
               found: 0,
               enqueued: [],
               already_queued: 0,
               no_longer_pending: 0
             }
    end

    test "does not touch an event that has a job, however old" do
      event = create_event!()
      make_older!(event, 600)
      [job] = jobs_of(event)

      stats = Inbox.requeue_stuck_events()

      assert stats.found == 0
      assert [%{id: id}] = jobs_of(event)
      assert id == job.id
    end

    test "does not touch recent events or finished ones" do
      recent = create_event!()
      delete_jobs!(recent)

      done = lost_event!(%{"entity" => %{"type" => "payment", "id" => "done"}})

      {:ok, _} =
        Inbox.update_event_delivery(done.id, %{
          status: :stored,
          attempts: 1,
          stored_at: DateTime.utc_now()
        })

      assert Inbox.requeue_stuck_events().found == 0
      assert jobs_of(recent) == []
      assert jobs_of(done) == []
    end

    test "running it again queues nothing new: the first run already gave them jobs" do
      lost_event!()

      assert %{found: 1, enqueued: [_]} = Inbox.requeue_stuck_events()
      assert %{found: 0, enqueued: []} = Inbox.requeue_stuck_events()
    end

    test "takes the same options as list_stuck_events/1" do
      young = lost_event!(%{"entity" => %{"type" => "payment", "id" => "y"}}, 2)

      assert Inbox.requeue_stuck_events().found == 0
      assert %{found: 1} = Inbox.requeue_stuck_events(older_than_minutes: 1)
      assert [_job] = jobs_of(young)
    end

    test "at most :limit events per run, oldest first; the next run takes the rest" do
      oldest = lost_event!(%{"entity" => %{"type" => "payment", "id" => "1"}}, 30)
      middle = lost_event!(%{"entity" => %{"type" => "payment", "id" => "2"}}, 20)
      newest = lost_event!(%{"entity" => %{"type" => "payment", "id" => "3"}}, 10)

      assert %{enqueued: [first_id]} = Inbox.requeue_stuck_events(limit: 1)
      assert first_id == oldest.id

      assert %{enqueued: [second_id]} = Inbox.requeue_stuck_events(limit: 1)
      assert second_id == middle.id

      assert %{enqueued: [third_id]} = Inbox.requeue_stuck_events(limit: 1)
      assert third_id == newest.id
    end

    test "an event whose last job was discarded is picked up again" do
      event = create_event!()
      make_older!(event, 60)
      set_job_state!(event, "discarded")

      assert %{enqueued: [id]} = Inbox.requeue_stuck_events()
      assert id == event.id
      assert jobs_of(event) |> Enum.map(& &1.state) |> Enum.sort() == ["available", "discarded"]
    end
  end
end
