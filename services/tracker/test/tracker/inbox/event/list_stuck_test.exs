defmodule Tracker.Inbox.Event.ListStuckTest do
  use Tracker.DataCase, async: true

  import Tracker.InboxFixtures

  alias Tracker.Inbox

  defp stuck_ids(opts \\ []), do: opts |> Inbox.list_stuck_events() |> Enum.map(& &1.id)

  # An event that is old and whose job was lost.
  defp lost_event!(minutes_old \\ 10, overrides \\ %{}) do
    event = create_event!(overrides)
    make_older!(event, minutes_old)
    delete_jobs!(event)
    event
  end

  describe "list_stuck_events/1" do
    test "lists an old received event whose job is gone" do
      event = lost_event!()

      assert stuck_ids() == [event.id]
    end

    test "does not list an event that has a job waiting: the normal case" do
      event = create_event!()
      make_older!(event, 60)

      assert stuck_ids() == []
    end

    for state <- ~w(available scheduled executing retryable) do
      test "does not list an event whose job is #{state}" do
        event = create_event!()
        make_older!(event, 60)
        set_job_state!(event, unquote(state))

        assert stuck_ids() == []
      end
    end

    for state <- ~w(completed cancelled discarded) do
      test "lists an event whose only job is #{state}: nobody is taking care of it" do
        event = create_event!()
        make_older!(event, 60)
        set_job_state!(event, unquote(state))

        assert stuck_ids() == [event.id]
      end
    end

    test "an event with one finished and one active job is not stuck" do
      event = create_event!()
      make_older!(event, 60)
      set_job_state!(event, "discarded")
      {:ok, :enqueued} = Inbox.enqueue_store_job(event.id)

      assert stuck_ids() == []
    end

    test "another event's job does not hide it" do
      event = lost_event!()
      create_event!(%{"entity" => %{"type" => "payment", "id" => "other"}})

      assert stuck_ids() == [event.id]
    end

    test "a job of another worker for the same event does not hide it" do
      event = lost_event!()

      %{inbox_id: event.id}
      |> Oban.Job.new(worker: "Some.Other.Worker", queue: "other")
      |> Oban.insert!()

      assert stuck_ids() == [event.id]
    end
  end

  describe "how old an event must be" do
    test "a recent event is left alone: its job may only be about to run" do
      event = create_event!()
      make_older!(event, 2)
      delete_jobs!(event)

      assert stuck_ids() == []
    end

    test "older_than_minutes sets the line, and the default is 5 minutes" do
      young = lost_event!(2)
      old = lost_event!(7, %{"entity" => %{"type" => "payment", "id" => "old"}})

      assert stuck_ids() == [old.id]
      assert stuck_ids(older_than_minutes: 1) |> Enum.sort() == Enum.sort([young.id, old.id])
      assert stuck_ids(older_than_minutes: 10) == []
    end

    test "zero minutes means everything received before now" do
      event = create_event!()
      delete_jobs!(event)
      Process.sleep(3)

      assert stuck_ids(older_than_minutes: 0) == [event.id]
    end
  end

  describe "only received events are stuck" do
    test "stored, failed and dead are not, even when old and without a job" do
      for {status, stored_at} <- [{:stored, DateTime.utc_now()}, {:failed, nil}, {:dead, nil}] do
        event = create_event!()

        {:ok, _} =
          Inbox.update_event_delivery(event.id, %{
            status: status,
            attempts: 1,
            stored_at: stored_at
          })

        make_older!(event, 60)
        delete_jobs!(event)

        assert stuck_ids() == [], "#{status}"
        Tracker.Repo.delete_all(Tracker.Inbox.Event)
      end
    end
  end

  describe "order and size" do
    test "oldest first" do
      newer = lost_event!(20, %{"entity" => %{"type" => "payment", "id" => "newer"}})
      oldest = lost_event!(60, %{"entity" => %{"type" => "payment", "id" => "oldest"}})
      middle = lost_event!(40, %{"entity" => %{"type" => "payment", "id" => "middle"}})

      assert stuck_ids() == [oldest.id, middle.id, newer.id]
    end

    test "at most :limit, so one run does a bounded amount of work" do
      events =
        for n <- 1..5,
            do: lost_event!(10 + n, %{"entity" => %{"type" => "payment", "id" => "p#{n}"}})

      oldest_two = events |> Enum.reverse() |> Enum.take(2) |> Enum.map(& &1.id)

      assert stuck_ids(limit: 2) == oldest_two
    end
  end

  describe "with many events" do
    test "the lookup starts from the partial index of received events" do
      run_sql!("""
      INSERT INTO events_inbox
        (source, event_id, payload, payload_hash, received_at, status, stored_at, inserted_at, updated_at)
      SELECT 'svc', 'id-' || n, '{}', 'sha256:' || repeat('a', 64),
             now() - ((n + 600) || ' seconds')::interval,
             (CASE WHEN n % 100 = 0 THEN 'received' ELSE 'stored' END)::events_inbox_status,
             CASE WHEN n % 100 = 0 THEN NULL ELSE now() END, now(), now()
      FROM generate_series(1, 5000) AS n
      """)

      run_sql!("ANALYZE events_inbox")

      assert length(stuck_ids(limit: 1_000)) == 50

      %{rows: plan} =
        run_sql!("""
        EXPLAIN SELECT e.id FROM events_inbox e
        WHERE e.status = 'received' AND e.received_at < now() - interval '5 minutes'
          AND NOT EXISTS (SELECT 1 FROM oban_jobs j WHERE j.worker = 'Tracker.Workers.StoreEvent'
            AND j.state IN ('available', 'scheduled', 'executing', 'retryable')
            AND j.args @> jsonb_build_object('inbox_id', e.id::text))
        ORDER BY e.received_at LIMIT 500
        """)

      assert plan |> List.flatten() |> Enum.join("\n") =~ "events_inbox_pending_index"
    end
  end

  defp run_sql!(sql), do: Tracker.Repo.query!(sql)
end
