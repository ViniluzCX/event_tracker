defmodule Tracker.EventStore.Entity.GetStateTest do
  use ExUnit.Case, async: true

  alias Tracker.EventStore

  defp stub_answer(status, json) do
    Req.Test.stub(Tracker.EventStore, fn conn ->
      conn |> Plug.Conn.put_status(status) |> Req.Test.json(json)
    end)
  end

  defp state_body do
    %{
      "entity" => %{"type" => "payment", "id" => "p1"},
      "state" => %{"status" => "completed"},
      "event_count" => 3,
      "first_event_at" => "2026-12-12T10:00:00Z",
      "last_event_at" => "2026-12-12T10:10:00Z",
      "last_event" => %{
        "id" => "C",
        "event" => "payment.completed",
        "occurred_at" => "2026-12-12T10:10:00Z"
      },
      "at" => nil,
      "known_at" => nil
    }
  end

  test "asks the entity's own path, encoded, with only source, at and known_at" do
    test_pid = self()

    Req.Test.stub(Tracker.EventStore, fn conn ->
      send(test_pid, {:request, conn.request_path, URI.decode_query(conn.query_string)})
      Req.Test.json(conn, state_body())
    end)

    params = %{
      "source" => "payment-service",
      "at" => "2026-12-12T10:07:00Z",
      "known_at" => "2026-12-12T11:00:00Z",
      "limit" => "5",
      "evil" => "x",
      "cursor" => nil
    }

    assert {:ok, _} = EventStore.get_entity_state("pay/ment", "p 1", params)

    assert_receive {:request, "/internal/v1/entities/pay%2Fment/p%201/state", query}

    assert query == %{
             "source" => "payment-service",
             "at" => "2026-12-12T10:07:00Z",
             "known_at" => "2026-12-12T11:00:00Z"
           }
  end

  test "gives the event-store's answer as it is" do
    stub_answer(200, state_body())

    assert {:ok, %{"state" => %{"status" => "completed"}, "event_count" => 3}} =
             EventStore.get_entity_state("payment", "p1", %{})
  end

  test "an entity without events is :not_found" do
    stub_answer(404, %{
      "error" => %{"code" => "not_found", "message" => "no events for this entity"}
    })

    assert {:error, :not_found} = EventStore.get_entity_state("payment", "ghost", %{})
  end

  test "a refused query comes through with its fields" do
    fields = [%{"field" => "at", "reason" => "must be an ISO-8601 UTC timestamp"}]

    stub_answer(422, %{
      "error" => %{
        "code" => "invalid_query",
        "message" => "m",
        "details" => %{"fields" => fields}
      }
    })

    assert {:error, {:invalid_query, ^fields}} =
             EventStore.get_entity_state("payment", "p1", %{"at" => "x"})
  end

  test "too many events is told apart from a bad query, with the limit and the count" do
    stub_answer(422, %{
      "error" => %{
        "code" => "too_many_events",
        "message" => "m",
        "details" => %{"limit" => 10_000, "found" => 10_001}
      }
    })

    assert {:error, {:too_many_events, %{"limit" => 10_000, "found" => 10_001}}} =
             EventStore.get_entity_state("payment", "p1", %{})
  end

  test "any other failure is unavailable" do
    for status <- [401, 500, 503] do
      stub_answer(status, %{"error" => %{"code" => "boom", "message" => "m"}})

      assert {:error, {:unavailable, %{"status" => ^status}}} =
               EventStore.get_entity_state("t", "i", %{})
    end

    stub_answer(200, %{"hello" => "world"})

    assert {:error, {:unavailable, %{"code" => "unexpected_response"}}} =
             EventStore.get_entity_state("t", "i", %{})

    Req.Test.stub(Tracker.EventStore, &Req.Test.transport_error(&1, :econnrefused))

    assert {:error, {:unavailable, %{"code" => "transport_error"}}} =
             EventStore.get_entity_state("t", "i", %{})
  end
end
