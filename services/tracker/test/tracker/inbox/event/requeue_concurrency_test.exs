defmodule Tracker.Inbox.Event.RequeueConcurrencyTest do
  @moduledoc """
  The two ways of giving an event another delivery, each run by many callers at once
  (the sandbox would serialize them, so it is off, as in the other concurrency tests).
  """
  use ExUnit.Case, async: false

  import Ecto.Query
  import Tracker.InboxFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Tracker.Inbox
  alias Tracker.Inbox.Event
  alias Tracker.Repo
  alias Tracker.Workers.StoreEvent

  setup do
    Sandbox.mode(Repo, :auto)
    cleanup()

    on_exit(fn ->
      cleanup()
      Sandbox.mode(Repo, :manual)
    end)
  end

  defp cleanup do
    Repo.delete_all(Event)
    Repo.delete_all(from j in Oban.Job, where: j.worker == ^Oban.Worker.to_string(StoreEvent))
  end

  defp run_concurrently(count, fun) do
    1..count
    |> Task.async_stream(fn _ -> fun.() end, max_concurrency: 20, timeout: 30_000)
    |> Enum.map(fn {:ok, result} -> result end)
  end

  test "20 people reviving the same dead event: one wins, one job" do
    event = create_event!()
    delete_jobs!(event)
    make_dead!(event)

    results = run_concurrently(20, fn -> Inbox.requeue_dead_event(event.id) end)

    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert Enum.count(results, &(&1 == {:error, :not_dead})) == 19
    assert [_one_job] = jobs_of(event)
    assert {:ok, %{status: :received, attempts: 0}} = Inbox.get_event(event.id)
  end

  test "several reconcilers at once: every stuck event gets exactly one job, in total" do
    events =
      for n <- 1..12 do
        event = create_event!(%{"entity" => %{"type" => "payment", "id" => "p-#{n}"}})
        make_older!(event, 30)
        delete_jobs!(event)
        event
      end

    results = run_concurrently(10, fn -> Inbox.requeue_stuck_events() end)

    all_enqueued = Enum.flat_map(results, & &1.enqueued)

    assert length(all_enqueued) == 12
    assert Enum.sort(all_enqueued) == events |> Enum.map(& &1.id) |> Enum.sort()
    for event <- events, do: assert(length(jobs_of(event)) == 1)
  end

  test "a reconciler and a person reviving at the same time never double an event's retries" do
    dead = create_event!() |> tap(&delete_jobs!/1) |> make_dead!()
    stuck = create_event!(%{"entity" => %{"type" => "payment", "id" => "stuck"}})
    make_older!(stuck, 30)
    delete_jobs!(stuck)

    tasks =
      for _ <- 1..10 do
        [
          fn -> Inbox.requeue_dead_event(dead.id) end,
          fn -> Inbox.requeue_stuck_events() end
        ]
      end
      |> List.flatten()

    tasks |> Task.async_stream(& &1.(), max_concurrency: 20, timeout: 30_000) |> Stream.run()

    assert length(jobs_of(dead)) == 1
    assert length(jobs_of(stuck)) == 1
  end
end
