defmodule Tracker.Workers.RequeueStuckEventsTest do
  use Tracker.DataCase, async: true
  use Oban.Testing, repo: Tracker.Repo

  import ExUnit.CaptureLog
  import Tracker.InboxFixtures

  alias Tracker.Inbox
  alias Tracker.Workers.RequeueStuckEvents

  @moduletag :capture_log

  defp stub_stored do
    Req.Test.stub(Tracker.EventStore, fn conn ->
      conn
      |> Plug.Conn.put_status(201)
      |> Req.Test.json(%{
        "status" => "created",
        "event" => %{"key" => "k", "stored_at" => "2026-12-12T10:30:07.123Z"}
      })
    end)
  end

  defp lose_the_job!(event, minutes_old \\ 10) do
    make_older!(event, minutes_old)
    delete_jobs!(event)
    event
  end

  describe "an event whose job was lost" do
    test "gets a new job, and is then delivered" do
      event = create_event!() |> lose_the_job!()
      assert Inbox.get_event(event.id) |> elem(1) |> Map.get(:status) == :received
      stub_stored()

      assert {:ok, %{found: 1, enqueued: [id]}} = perform_job(RequeueStuckEvents, %{})
      assert id == event.id

      assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :ingestion)

      assert {:ok, %{status: :stored}} = Inbox.get_event(event.id)
    end

    test "is recovered when its job was discarded (for example, a crash on the last attempt)" do
      event = create_event!()
      make_older!(event, 60)
      set_job_state!(event, "discarded")
      stub_stored()

      assert {:ok, %{enqueued: [_]}} = perform_job(RequeueStuckEvents, %{})
      assert %{success: 1} = Oban.drain_queue(queue: :ingestion)

      assert {:ok, %{status: :stored}} = Inbox.get_event(event.id)
    end

    test "is recovered when its job was completed but the event never left received" do
      event = create_event!()
      make_older!(event, 60)
      set_job_state!(event, "completed")
      stub_stored()

      assert {:ok, %{enqueued: [_]}} = perform_job(RequeueStuckEvents, %{})
      assert %{success: 1} = Oban.drain_queue(queue: :ingestion)

      assert {:ok, %{status: :stored}} = Inbox.get_event(event.id)
    end
  end

  describe "events that are fine" do
    test "an event with a job waiting is left alone, however old" do
      event = create_event!()
      make_older!(event, 600)
      [job] = jobs_of(event)

      assert {:ok, %{found: 0, enqueued: []}} = perform_job(RequeueStuckEvents, %{})
      assert [%{id: id}] = jobs_of(event)
      assert id == job.id
    end

    test "a retrying event keeps its own retry schedule: it is not queued a second time" do
      event = create_event!()
      make_older!(event, 600)
      set_job_state!(event, "retryable")

      assert {:ok, %{found: 0}} = perform_job(RequeueStuckEvents, %{})
      assert length(jobs_of(event)) == 1
    end

    test "a recent event is left alone" do
      event = create_event!()
      delete_jobs!(event)

      assert {:ok, %{found: 0}} = perform_job(RequeueStuckEvents, %{})
      assert jobs_of(event) == []
    end

    test "stored, failed and dead events are left alone" do
      stored = create_event!() |> lose_the_job!()

      {:ok, _} =
        Inbox.update_event_delivery(stored.id, %{
          status: :stored,
          attempts: 1,
          stored_at: DateTime.utc_now()
        })

      dead = create_event!() |> lose_the_job!() |> make_dead!()

      assert {:ok, %{found: 0}} = perform_job(RequeueStuckEvents, %{})
      assert jobs_of(stored) == []
      assert jobs_of(dead) == []
    end
  end

  describe "arguments" do
    test "older_than_minutes moves the line (the cron sends none, the default is 5)" do
      event = create_event!() |> lose_the_job!(2)

      assert {:ok, %{found: 0}} = perform_job(RequeueStuckEvents, %{})
      assert {:ok, %{enqueued: [id]}} = perform_job(RequeueStuckEvents, %{older_than_minutes: 1})
      assert id == event.id
    end

    test "limit bounds the work of one run" do
      for n <- 1..3,
          do:
            create_event!(%{"entity" => %{"type" => "payment", "id" => "p#{n}"}})
            |> lose_the_job!()

      assert {:ok, %{found: 2, enqueued: [_, _]}} = perform_job(RequeueStuckEvents, %{limit: 2})
      assert {:ok, %{found: 1, enqueued: [_]}} = perform_job(RequeueStuckEvents, %{limit: 2})
      assert {:ok, %{found: 0}} = perform_job(RequeueStuckEvents, %{limit: 2})
    end
  end

  describe "logging" do
    test "a warning when it had to queue something, with ids and no payload" do
      event = create_event!() |> lose_the_job!()

      log = capture_log(fn -> perform_job(RequeueStuckEvents, %{}) end)

      assert log =~ "RequeueStuckEvents: 1 of 1 events had no active job"
      assert log =~ event.id
      refute log =~ "15000"
      refute log =~ "sha256"
    end

    test "names at most the first 10 ids, however many it found" do
      events =
        for n <- 1..12 do
          create_event!(%{"entity" => %{"type" => "payment", "id" => "p#{n}"}}) |> lose_the_job!()
        end

      log = capture_log(fn -> perform_job(RequeueStuckEvents, %{}) end)

      # The log is global: other tests running at the same time write to it too.
      [our_line] = log |> String.split("\n") |> Enum.filter(&(&1 =~ "RequeueStuckEvents:"))
      assert our_line =~ "12 of 12 events"

      named = Enum.count(events, &(our_line =~ &1.id))
      assert named == 10
    end

    test "says nothing when everything is fine" do
      create_event!()

      log = capture_log(fn -> perform_job(RequeueStuckEvents, %{}) end)

      refute log =~ "RequeueStuckEvents"
    end
  end

  describe "how it is run" do
    test "on the maintenance queue, once: the next tick is the retry" do
      job = RequeueStuckEvents.new(%{})

      assert job.changes.queue == "maintenance"
      assert job.changes.max_attempts == 1
    end

    test "every 5 minutes, by the cron plugin, and the schedule is valid" do
      oban = Config.Reader.read!("config/config.exs", env: :dev)[:tracker][Oban]

      {Oban.Plugins.Cron, cron_opts} =
        Enum.find(oban[:plugins], &match?({Oban.Plugins.Cron, _}, &1))

      assert {"*/5 * * * *", RequeueStuckEvents} in cron_opts[:crontab]
      assert Oban.Cron.validate(cron_opts) == :ok
      assert oban[:queues][:maintenance] == 1
    end
  end
end
