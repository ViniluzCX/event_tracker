defmodule Tracker.Metrics.Inbox.IndexesTest do
  use Tracker.DataCase, async: true

  # The metrics read the inbox every few seconds, so each query must be answerable from a
  # small partial index. With sequential scans off, the plan can only name an index if the
  # query states the condition the index was built with.
  defp plan(sql) do
    Repo.query!("SET LOCAL enable_seqscan = off")
    %{rows: rows} = Repo.query!("EXPLAIN " <> sql)
    rows |> List.flatten() |> Enum.join("\n")
  end

  test "counting received events and finding the oldest use the pending index" do
    assert plan("SELECT count(*) FROM events_inbox WHERE status = 'received'") =~
             "events_inbox_pending_index"

    assert plan("SELECT min(received_at) FROM events_inbox WHERE status = 'received'") =~
             "events_inbox_pending_index"
  end

  test "counting failed and dead events uses their own index" do
    sql =
      "SELECT status, count(*) FROM events_inbox WHERE status IN ('failed', 'dead') GROUP BY status"

    assert plan(sql) =~ "events_inbox_given_up_index"
  end

  test "the given-up index holds only failed and dead events" do
    %{rows: [[definition]]} =
      Repo.query!(
        "SELECT indexdef FROM pg_indexes WHERE indexname = 'events_inbox_given_up_index'"
      )

    assert definition =~ "failed"
    assert definition =~ "dead"
    refute definition =~ "stored"
    refute definition =~ "received"
  end
end
