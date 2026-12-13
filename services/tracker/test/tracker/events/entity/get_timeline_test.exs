defmodule Tracker.Events.Entity.GetTimelineTest do
  use ExUnit.Case, async: true

  alias Tracker.Events

  test "asks for the entity's events, only from the key's source, and no 'type' filter" do
    test_pid = self()

    Req.Test.stub(Tracker.EventStore, fn conn ->
      send(test_pid, {:request, conn.request_path, URI.decode_query(conn.query_string)})
      Req.Test.json(conn, %{"items" => [], "next_cursor" => nil})
    end)

    assert {:ok, _} =
             Events.get_entity_timeline("payment-service", "payment", "p-1", %{
               "source" => "user-service",
               "type" => "x",
               "limit" => "3",
               "order" => "desc"
             })

    assert_receive {:request, "/internal/v1/entities/payment/p-1/events", query}
    assert query == %{"source" => "payment-service", "limit" => "3", "order" => "desc"}
  end
end
