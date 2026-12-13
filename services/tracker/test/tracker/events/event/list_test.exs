defmodule Tracker.Events.Event.ListTest do
  use ExUnit.Case, async: true

  alias Tracker.Events

  defp capture_query do
    test_pid = self()

    Req.Test.stub(Tracker.EventStore, fn conn ->
      send(test_pid, {:request, conn.request_path, URI.decode_query(conn.query_string)})
      Req.Test.json(conn, %{"items" => [], "next_cursor" => nil})
    end)
  end

  test "always asks for the key's own source" do
    capture_query()

    assert {:ok, _} = Events.list_events("payment-service", %{})

    assert_receive {:request, "/internal/v1/events", %{"source" => "payment-service"}}
  end

  test "a source in the params cannot widen it" do
    capture_query()

    Events.list_events("payment-service", %{"source" => "user-service"})

    assert_receive {:request, _, %{"source" => "payment-service"}}
  end

  test "passes the filters and nothing else" do
    capture_query()

    Events.list_events("payment-service", %{
      "type" => "a.b",
      "limit" => "5",
      "order" => "asc",
      "debug" => "1"
    })

    assert_receive {:request, _, query}

    assert query == %{
             "source" => "payment-service",
             "type" => "a.b",
             "limit" => "5",
             "order" => "asc"
           }
  end

  test "the event-store's refusals come through" do
    Req.Test.stub(Tracker.EventStore, fn conn ->
      conn
      |> Plug.Conn.put_status(422)
      |> Req.Test.json(%{
        "error" => %{
          "code" => "invalid_query",
          "message" => "m",
          "details" => %{"fields" => [%{"field" => "limit"}]}
        }
      })
    end)

    assert {:error, {:invalid_query, [%{"field" => "limit"}]}} =
             Events.list_events("s", %{"limit" => "0"})
  end
end
