defmodule Tracker.EventStore.Event.ListTest do
  use ExUnit.Case, async: true

  alias Tracker.EventStore

  defp stub_answer(status, json) do
    Req.Test.stub(Tracker.EventStore, fn conn ->
      conn |> Plug.Conn.put_status(status) |> Req.Test.json(json)
    end)
  end

  defp page, do: %{"items" => [%{"id" => "01"}], "next_cursor" => "abc"}

  test "sends a GET with the known filters as the query, and nothing else" do
    test_pid = self()

    Req.Test.stub(Tracker.EventStore, fn conn ->
      send(test_pid, {:request, conn.request_path, conn.query_string})
      Req.Test.json(conn, page())
    end)

    params = %{
      "source" => "payment-service",
      "limit" => "10",
      "order" => "asc",
      "evil" => "x",
      "type" => nil
    }

    assert {:ok, _} = EventStore.list_events(params)

    assert_receive {:request, "/internal/v1/events", query}

    assert URI.decode_query(query) == %{
             "source" => "payment-service",
             "limit" => "10",
             "order" => "asc"
           }
  end

  test "gives the items and the next cursor, and nothing else the event-store said" do
    stub_answer(200, Map.put(page(), "internal_detail", "x"))

    assert {:ok, %{"items" => [%{"id" => "01"}], "next_cursor" => "abc"} = result} =
             EventStore.list_events(%{})

    assert Map.keys(result) |> Enum.sort() == ["items", "next_cursor"]
  end

  test "the last page has a nil cursor" do
    stub_answer(200, %{"items" => []})

    assert {:ok, %{"items" => [], "next_cursor" => nil}} = EventStore.list_events(%{})
  end

  test "a refused query is passed on with its fields" do
    fields = [%{"field" => "limit", "reason" => "must be between 1 and 200"}]

    stub_answer(422, %{
      "error" => %{
        "code" => "invalid_query",
        "message" => "m",
        "details" => %{"fields" => fields}
      }
    })

    assert {:error, {:invalid_query, ^fields}} = EventStore.list_events(%{"limit" => "9999"})
  end

  test "any other failure is unavailable" do
    for status <- [401, 500, 503] do
      stub_answer(status, %{"error" => %{"code" => "boom", "message" => "m"}})

      assert {:error, {:unavailable, %{"status" => ^status}}} = EventStore.list_events(%{})
    end

    stub_answer(200, %{"nope" => true})

    assert {:error, {:unavailable, %{"code" => "unexpected_response"}}} =
             EventStore.list_events(%{})

    Req.Test.stub(Tracker.EventStore, &Req.Test.transport_error(&1, :timeout))
    assert {:error, {:unavailable, %{"code" => "transport_error"}}} = EventStore.list_events(%{})
  end
end
