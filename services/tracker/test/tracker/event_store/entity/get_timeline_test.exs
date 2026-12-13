defmodule Tracker.EventStore.Entity.GetTimelineTest do
  use ExUnit.Case, async: true

  alias Tracker.EventStore

  test "asks for the entity's own path, with the source filter, and encodes the path" do
    test_pid = self()

    Req.Test.stub(Tracker.EventStore, fn conn ->
      send(test_pid, {:request, conn.request_path, conn.query_string})
      Req.Test.json(conn, %{"items" => [], "next_cursor" => nil})
    end)

    assert {:ok, %{"items" => []}} =
             EventStore.get_entity_timeline("pay/ment", "p 1", %{
               "source" => "payment-service",
               "order" => "desc"
             })

    assert_receive {:request, path, query}
    assert path == "/internal/v1/entities/pay%2Fment/p%201/events"
    assert URI.decode_query(query) == %{"source" => "payment-service", "order" => "desc"}
  end

  test "an entity without events is an empty page, not an error" do
    Req.Test.stub(Tracker.EventStore, &Req.Test.json(&1, %{"items" => [], "next_cursor" => nil}))

    assert {:ok, %{"items" => [], "next_cursor" => nil}} =
             EventStore.get_entity_timeline("t", "i", %{})
  end

  test "a refused query and an unavailable event-store are told apart" do
    Req.Test.stub(Tracker.EventStore, fn conn ->
      conn
      |> Plug.Conn.put_status(422)
      |> Req.Test.json(%{
        "error" => %{
          "code" => "invalid_query",
          "message" => "m",
          "details" => %{"fields" => [%{"field" => "cursor"}]}
        }
      })
    end)

    assert {:error, {:invalid_query, [%{"field" => "cursor"}]}} =
             EventStore.get_entity_timeline("t", "i", %{"cursor" => "x"})

    Req.Test.stub(Tracker.EventStore, fn conn ->
      conn
      |> Plug.Conn.put_status(503)
      |> Req.Test.json(%{"error" => %{"code" => "down", "message" => "m"}})
    end)

    assert {:error, {:unavailable, %{"status" => 503}}} =
             EventStore.get_entity_timeline("t", "i", %{})
  end
end
