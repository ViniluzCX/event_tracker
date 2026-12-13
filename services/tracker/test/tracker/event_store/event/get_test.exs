defmodule Tracker.EventStore.Event.GetTest do
  use ExUnit.Case, async: true

  alias Tracker.EventStore

  @token "test-internal-token"

  defp stub_answer(status, json) do
    Req.Test.stub(Tracker.EventStore, fn conn ->
      conn |> Plug.Conn.put_status(status) |> Req.Test.json(json)
    end)
  end

  defp event, do: %{"id" => "01J9Z3K8M2Q4R6T8V0WXYZ1234", "source" => "payment-service"}

  test "sends a GET to the event's own path with the internal token and a request id" do
    test_pid = self()

    Req.Test.stub(Tracker.EventStore, fn conn ->
      send(test_pid, {:request, conn.method, conn.request_path, conn.req_headers})
      Req.Test.json(conn, event())
    end)

    assert {:ok, _} =
             EventStore.get_event("payment-service", "01J9Z3K8M2Q4R6T8V0WXYZ1234",
               request_id: "rid-1"
             )

    assert_receive {:request, "GET", path, headers}
    assert path == "/internal/v1/events/payment-service/01J9Z3K8M2Q4R6T8V0WXYZ1234"
    assert {"authorization", "Bearer " <> @token} in headers
    assert {"x-request-id", "rid-1"} in headers
  end

  test "a source or id with special characters cannot change the path" do
    test_pid = self()

    Req.Test.stub(Tracker.EventStore, fn conn ->
      send(test_pid, {:path, conn.request_path})
      Req.Test.json(conn, event())
    end)

    EventStore.get_event("a/b", "x y?z", [])

    assert_receive {:path, path}
    assert path == "/internal/v1/events/a%2Fb/x%20y%3Fz"
  end

  test "200 with the event gives the event as it is" do
    stub_answer(200, event())

    assert {:ok, %{"id" => "01J9Z3K8M2Q4R6T8V0WXYZ1234"}} =
             EventStore.get_event("payment-service", "x")
  end

  test "404 is :not_found, not a failure" do
    stub_answer(404, %{"error" => %{"code" => "not_found", "message" => "no such event"}})

    assert {:error, :not_found} = EventStore.get_event("payment-service", "nope")
  end

  test "any other status means the event-store could not answer" do
    for status <- [401, 403, 500, 503] do
      stub_answer(status, %{"error" => %{"code" => "boom", "message" => "m"}})

      assert {:error, {:unavailable, %{"status" => ^status}}} = EventStore.get_event("s", "i")
    end
  end

  test "a 200 that is not an event is not taken for one" do
    stub_answer(200, %{"hello" => "world"})

    assert {:error, {:unavailable, %{"code" => "unexpected_response"}}} =
             EventStore.get_event("s", "i")
  end

  test "a transport failure is unavailable" do
    Req.Test.stub(Tracker.EventStore, &Req.Test.transport_error(&1, :econnrefused))

    assert {:error, {:unavailable, %{"code" => "transport_error"}}} =
             EventStore.get_event("s", "i")
  end
end
