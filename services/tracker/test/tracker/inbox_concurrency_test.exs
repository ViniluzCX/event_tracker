defmodule Tracker.InboxConcurrencyTest do
  @moduledoc """
  Real races between requests. The SQL sandbox runs a test on one shared connection,
  which would serialize everything and prove nothing, so here the sandbox is off:
  every task has its own connection, rows are really committed, and the test cleans
  them up. It is not async so that no other test sees the sandbox switched off.
  """
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias Tracker.Ingestion.EventParams
  alias Tracker.Inbox
  alias Tracker.Inbox.Event
  alias Tracker.Repo
  alias Tracker.Workers.StoreEvent

  @source "concurrency-test"
  @workers 20

  setup do
    Sandbox.mode(Repo, :auto)
    cleanup()

    on_exit(fn ->
      cleanup()
      Sandbox.mode(Repo, :manual)
    end)
  end

  defp cleanup do
    Repo.delete_all(from e in Event, where: e.source == ^@source)
    Repo.delete_all(from j in Oban.Job, where: j.worker == ^Oban.Worker.to_string(StoreEvent))
  end

  defp valid_parsed_event(id, amount \\ 15_000) do
    {:ok, parsed} =
      EventParams.validate_and_normalize(
        %{
          "id" => id,
          "event" => "payment.completed",
          "entity" => %{"type" => "payment", "id" => "payment-123"},
          "timestamp" => "2026-12-12T10:30:00Z",
          "properties" => %{"amount" => amount}
        },
        @source
      )

    parsed
  end

  defp run_concurrently(inputs, fun) do
    inputs
    |> Task.async_stream(fun, max_concurrency: @workers, timeout: 60_000)
    |> Enum.map(fn {:ok, result} -> result end)
  end

  defp count_rows(schema_query), do: Repo.aggregate(schema_query, :count)

  defp count_jobs_for_inbox_id(inbox_id) do
    count_rows(from j in Oban.Job, where: fragment("?->>'inbox_id' = ?", j.args, ^inbox_id))
  end

  test "many identical requests at once: one row, one job, one accepted" do
    ulid = "01J9Z3K8M2Q4R6T8V0WXYZ0001"
    parsed = valid_parsed_event(ulid)

    results = run_concurrently(1..100, fn _ -> Inbox.insert_event_and_enqueue_job(parsed) end)

    assert Enum.count(results, &match?({:accepted, _}, &1)) == 1
    assert Enum.count(results, &match?({:duplicate, _}, &1)) == 99

    [row] = Repo.all(from e in Event, where: e.source == ^@source)
    assert row.status == :received
    assert count_jobs_for_inbox_id(row.id) == 1
    assert count_rows(Oban.Job) == 1

    ids = for {_, entry} <- results, do: entry.id
    assert Enum.uniq(ids) == [row.id], "every caller was told about the same row"
  end

  test "the race is decided the same way for many events at the same time" do
    ids = for n <- 1..10, do: "01J9Z3K8M2Q4R6T8V0WXYZ01#{String.pad_leading("#{n}", 2, "0")}"

    inputs = for id <- ids, _ <- 1..@workers, do: valid_parsed_event(id)

    results = run_concurrently(inputs, &Inbox.insert_event_and_enqueue_job/1)

    assert length(results) == 10 * @workers
    assert Enum.count(results, &match?({:accepted, _}, &1)) == 10

    assert count_rows(from e in Event, where: e.source == ^@source) == 10
    assert count_rows(Oban.Job) == 10

    for row <- Repo.all(from e in Event, where: e.source == ^@source) do
      assert count_jobs_for_inbox_id(row.id) == 1
    end
  end

  test "two different payloads racing for one id: one wins, nothing is overwritten" do
    id = "01J9Z3K8M2Q4R6T8V0WXYZ0002"
    a = valid_parsed_event(id, 1)
    b = valid_parsed_event(id, 2)

    results =
      1..100
      |> run_concurrently(fn n ->
        Inbox.insert_event_and_enqueue_job(if rem(n, 2) == 0, do: a, else: b)
      end)

    assert Enum.count(results, &match?({:accepted, _}, &1)) == 1

    [row] = Repo.all(from e in Event, where: e.source == ^@source)
    winner_hash = row.payload_hash
    assert winner_hash in [a.payload_hash, b.payload_hash]

    for {kind, entry} <- results do
      assert entry.payload_hash == winner_hash, "#{kind} must report the stored row"
    end

    assert Enum.all?(results, fn
             {:accepted, _} -> true
             {:duplicate, entry} -> entry.payload_hash == winner_hash
             {:conflict, entry} -> entry.payload_hash == winner_hash
           end)

    loser_hash = if winner_hash == a.payload_hash, do: b.payload_hash, else: a.payload_hash
    losers = Enum.count(results, fn {kind, _} -> kind == :conflict end)
    assert losers > 0, "some of the 100 requests carried the losing payload"
    assert Repo.get!(Event, row.id).payload_hash != loser_hash

    assert count_jobs_for_inbox_id(row.id) == 1
    assert count_rows(Oban.Job) == 1
  end
end
