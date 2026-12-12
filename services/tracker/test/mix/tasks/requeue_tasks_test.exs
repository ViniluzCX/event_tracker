defmodule Mix.Tasks.Tracker.RequeueTasksTest do
  # The tasks print through Mix.shell, which is global, so these tests cannot run in parallel.
  use Tracker.DataCase, async: false

  import Tracker.InboxFixtures

  alias Mix.Tasks.Tracker.{RequeueDeadEvents, RequeueStuckEvents}
  alias Tracker.Inbox

  setup do
    previous = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(previous) end)
    :ok
  end

  defp printed_output do
    receive do
      {:mix_shell, :info, [text]} -> text
    after
      0 -> flunk("the task printed nothing")
    end
  end

  defp lost_event!(overrides \\ %{}, minutes_old \\ 10) do
    event = create_event!(overrides)
    make_older!(event, minutes_old)
    delete_jobs!(event)
    event
  end

  describe "tracker.requeue_stuck_events" do
    test "queues the lost jobs and says how many" do
      first = lost_event!(%{"entity" => %{"type" => "payment", "id" => "a"}})
      second = lost_event!(%{"entity" => %{"type" => "payment", "id" => "b"}})

      RequeueStuckEvents.run([])

      output = printed_output()
      assert output =~ "Found 2 stuck event(s)"
      assert output =~ "2 queued again"
      assert length(jobs_of(first)) == 1
      assert length(jobs_of(second)) == 1
    end

    test "says so when nothing is stuck, and changes nothing" do
      event = create_event!()

      RequeueStuckEvents.run([])

      assert printed_output() =~ "No stuck events"
      assert length(jobs_of(event)) == 1
    end

    test "--older-than-minutes and --limit are passed on" do
      young = lost_event!(%{"entity" => %{"type" => "payment", "id" => "y"}}, 2)
      other = lost_event!(%{"entity" => %{"type" => "payment", "id" => "o"}}, 3)

      RequeueStuckEvents.run([])
      assert printed_output() =~ "No stuck events"

      RequeueStuckEvents.run(["--older-than-minutes", "1", "--limit", "1"])
      assert printed_output() =~ "Found 1 stuck event(s)"

      assert length(jobs_of(young)) + length(jobs_of(other)) == 1
    end

    test "refuses unknown options, stray arguments and values out of range" do
      for args <- [
            ["--nope"],
            ["extra"],
            ["--limit", "abc"],
            ["--limit", "0"],
            ["--older-than-minutes", "-1"]
          ] do
        assert_raise Mix.Error, fn -> RequeueStuckEvents.run(args) end
      end
    end
  end

  describe "tracker.requeue_dead_events" do
    test "revives one event by id" do
      event = create_event!() |> tap(&delete_jobs!/1) |> make_dead!()

      RequeueDeadEvents.run([event.id])

      assert printed_output() =~ "Event #{event.id} is waiting for delivery again"
      assert {:ok, %{status: :received, attempts: 0}} = Inbox.get_event(event.id)
      assert length(jobs_of(event)) == 1
    end

    test "--all revives every dead event and leaves the others alone" do
      dead =
        for n <- 1..3,
            do:
              create_event!(%{"entity" => %{"type" => "payment", "id" => "d#{n}"}})
              |> tap(&delete_jobs!/1)
              |> make_dead!()

      alive = create_event!()

      RequeueDeadEvents.run(["--all"])

      assert printed_output() =~ "3 of 3 dead event(s)"
      for event <- dead, do: assert({:ok, %{status: :received}} = Inbox.get_event(event.id))
      assert length(jobs_of(alive)) == 1
    end

    test "--all with nothing dead says so" do
      create_event!()

      RequeueDeadEvents.run(["--all"])

      assert printed_output() =~ "No dead events"
    end

    test "an event that is not dead cannot be revived, and nothing changes" do
      event = create_event!()

      assert_raise Mix.Error, ~r/is not dead/, fn -> RequeueDeadEvents.run([event.id]) end
      assert length(jobs_of(event)) == 1
    end

    test "an unknown id fails" do
      assert_raise Mix.Error, ~r/no event with id/, fn ->
        RequeueDeadEvents.run([Ecto.UUID.generate()])
      end

      assert_raise Mix.Error, ~r/no event with id/, fn -> RequeueDeadEvents.run(["nope"]) end
    end

    test "needs an id or --all" do
      for args <- [[], ["a", "b"], ["--everything"]] do
        assert_raise Mix.Error, fn -> RequeueDeadEvents.run(args) end
      end
    end
  end
end
