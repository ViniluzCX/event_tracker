defmodule Tracker.Inbox.Event.UpdateConcurrencyTest do
  @moduledoc """
  Two workers finishing the same event at once. The sandbox runs a test on one shared
  connection, which would serialize them, so here it is off: every task has its own
  connection and the test cleans up what it commits. Not async for the same reason as
  FindOrCreateConcurrencyTest.
  """
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias Tracker.Inbox
  alias Tracker.Inbox.Event
  alias Tracker.Ingestion.EventParams
  alias Tracker.Repo
  alias Tracker.Workers.StoreEvent

  @source "update-concurrency-test"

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

  defp create_event!(event_id) do
    {:ok, parsed} =
      EventParams.validate_and_normalize(
        %{
          "id" => event_id,
          "event" => "payment.completed",
          "entity" => %{"type" => "payment", "id" => "p1"},
          "timestamp" => "2026-12-12T10:30:00Z"
        },
        @source
      )

    {:created, event} = Inbox.find_or_create_event(parsed)
    event
  end

  test "of many workers finishing one event, exactly one writes and nothing is mixed" do
    event = create_event!("01J9Z3K8M2Q4R6T8V0WXYZ0001")

    results =
      1..40
      |> Task.async_stream(
        fn n ->
          attrs =
            if rem(n, 2) == 0,
              do: %{status: :stored, attempts: n, stored_at: DateTime.utc_now()},
              else: %{status: :failed, attempts: n, last_error: %{"by" => n}}

          {n, Inbox.update_event_delivery(event.id, attrs)}
        end,
        max_concurrency: 20,
        timeout: 30_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    winners = for {n, {:ok, _}} <- results, do: n
    assert [winner] = winners
    assert Enum.count(results, fn {_n, result} -> result == {:error, :not_pending} end) == 39

    {:ok, final} = Inbox.get_event(event.id)
    assert final.attempts == winner

    if rem(winner, 2) == 0 do
      assert final.status == :stored and final.stored_at != nil and final.last_error == nil
    else
      assert final.status == :failed and final.stored_at == nil and
               final.last_error == %{"by" => winner}
    end
  end

  test "many events finished at the same time each get exactly one result" do
    events =
      for n <- 1..10,
          do: create_event!("01J9Z3K8M2Q4R6T8V0WXYZ01#{String.pad_leading("#{n}", 2, "0")}")

    inputs = for event <- events, _ <- 1..10, do: event.id

    results =
      inputs
      |> Task.async_stream(
        fn id ->
          Inbox.update_event_delivery(id, %{
            status: :stored,
            attempts: 1,
            stored_at: DateTime.utc_now()
          })
        end,
        max_concurrency: 20,
        timeout: 30_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.count(results, &match?({:ok, _}, &1)) == 10
    assert Enum.count(results, &(&1 == {:error, :not_pending})) == 90

    assert Repo.aggregate(
             from(e in Event, where: e.source == ^@source and e.status == :stored),
             :count
           ) == 10
  end
end
