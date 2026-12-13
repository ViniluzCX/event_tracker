defmodule Tracker.Inbox.Event.EnqueueJobConcurrencyTest do
  @moduledoc """
  Several callers queuing a job for the same event at once (two reconcilers, a
  reconciler and a person at the console). The sandbox would serialize them, so it is
  off here, as in the other concurrency tests.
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

  test "30 callers at once leave exactly one job" do
    event = create_event!()
    delete_jobs!(event)

    results =
      1..30
      |> Task.async_stream(fn _ -> Inbox.enqueue_store_job(event.id) end,
        max_concurrency: 20,
        timeout: 30_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.count(results, &(&1 == {:ok, :enqueued})) == 1
    assert Enum.count(results, &(&1 == {:ok, :already_queued})) == 29
    assert [_one_job] = jobs_of(event)
  end

  test "many events, many callers each: one job per event" do
    events =
      for n <- 1..8 do
        event = create_event!(%{"entity" => %{"type" => "payment", "id" => "p-#{n}"}})
        delete_jobs!(event)
        event
      end

    ids = for event <- events, _ <- 1..10, do: event.id

    results =
      ids
      |> Task.async_stream(&Inbox.enqueue_store_job/1, max_concurrency: 20, timeout: 30_000)
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.count(results, &(&1 == {:ok, :enqueued})) == 8

    for event <- events, do: assert(length(jobs_of(event)) == 1)
  end
end
