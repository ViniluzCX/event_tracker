defmodule Tracker.Inbox.Event.ListDeadTest do
  use Tracker.DataCase, async: true

  import Tracker.InboxFixtures

  alias Tracker.Inbox

  test "lists only dead events" do
    dead = create_event!() |> make_dead!()
    create_event!()
    failed = create_event!()
    {:ok, _} = Inbox.update_event_delivery(failed.id, %{status: :failed, attempts: 1})

    assert Inbox.list_dead_events() |> Enum.map(& &1.id) == [dead.id]
  end

  test "oldest first, and at most :limit" do
    newer = create_event!() |> make_dead!()
    older = create_event!() |> make_dead!()
    make_older!(older, 60)

    assert Inbox.list_dead_events() |> Enum.map(& &1.id) == [older.id, newer.id]
    assert Inbox.list_dead_events(limit: 1) |> Enum.map(& &1.id) == [older.id]
  end

  test "an empty inbox has no dead events" do
    assert Inbox.list_dead_events() == []
  end
end
