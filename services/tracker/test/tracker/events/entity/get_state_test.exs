defmodule Tracker.Events.Entity.GetStateTest do
  use ExUnit.Case, async: true

  alias Tracker.Events

  defp capture_query(status \\ 200, body \\ %{"state" => %{}, "event_count" => 1}) do
    test_pid = self()

    Req.Test.stub(Tracker.EventStore, fn conn ->
      send(test_pid, {:request, conn.request_path, URI.decode_query(conn.query_string)})
      conn |> Plug.Conn.put_status(status) |> Req.Test.json(body)
    end)
  end

  test "always asks for the key's own source, and a source in the params cannot widen it" do
    capture_query()

    assert {:ok, _} =
             Events.get_entity_state("payment-service", "payment", "p1", %{
               "source" => "user-service"
             })

    assert_receive {:request, "/internal/v1/entities/payment/p1/state",
                    %{"source" => "payment-service"}}
  end

  test "passes at and known_at, and nothing else" do
    capture_query()

    Events.get_entity_state("payment-service", "payment", "p1", %{
      "at" => "2026-12-12T10:07:00Z",
      "known_at" => "2026-12-12T11:00:00Z",
      "limit" => "9",
      "type" => "x"
    })

    assert_receive {:request, _, query}

    assert query == %{
             "source" => "payment-service",
             "at" => "2026-12-12T10:07:00Z",
             "known_at" => "2026-12-12T11:00:00Z"
           }
  end

  test "an entity without events is :entity_not_found, not the event's :not_found" do
    capture_query(404, %{"error" => %{"code" => "not_found", "message" => "m"}})

    assert {:error, :entity_not_found} =
             Events.get_entity_state("payment-service", "payment", "ghost", %{})
  end

  test "the other failures come through as they are" do
    capture_query(422, %{
      "error" => %{
        "code" => "too_many_events",
        "message" => "m",
        "details" => %{"limit" => 1, "found" => 2}
      }
    })

    assert {:error, {:too_many_events, %{"limit" => 1}}} =
             Events.get_entity_state("s", "t", "i", %{})

    capture_query(503, %{"error" => %{"code" => "x", "message" => "m"}})

    assert {:error, {:unavailable, %{"status" => 503}}} =
             Events.get_entity_state("s", "t", "i", %{})
  end
end
