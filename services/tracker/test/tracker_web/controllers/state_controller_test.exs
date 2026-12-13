defmodule TrackerWeb.StateControllerTest do
  use TrackerWeb.ConnCase, async: true

  alias Tracker.Accounts

  @moduletag :capture_log

  setup do
    {:ok, _api_key, key} = Accounts.create_api_key("payment-service")
    %{key: key}
  end

  defp get_as(conn, path, key),
    do: conn |> put_req_header("authorization", "Bearer " <> key) |> get(path)

  defp stub_event_store(status, json) do
    test_pid = self()

    Req.Test.stub(Tracker.EventStore, fn conn ->
      send(
        test_pid,
        {:event_store_called, conn.request_path, URI.decode_query(conn.query_string)}
      )

      conn |> Plug.Conn.put_status(status) |> Req.Test.json(json)
    end)
  end

  defp state_answer do
    %{
      "entity" => %{"type" => "payment", "id" => "payment-123"},
      "state" => %{"amount" => 15_000, "status" => "completed", "note" => nil},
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

  @path "/api/v1/entities/payment/payment-123/state"

  test "needs an API key", %{conn: conn} do
    assert %{"error" => %{"code" => "unauthorized"}} = conn |> get(@path) |> json_response(401)
  end

  test "gives the state, under data, with the source it was worked out for", %{
    conn: conn,
    key: key
  } do
    stub_event_store(200, state_answer())

    %{"data" => data} = conn |> get_as(@path, key) |> json_response(200)

    assert data["state"] == %{"amount" => 15_000, "status" => "completed", "note" => nil}
    assert data["event_count"] == 3
    assert data["source"] == "payment-service"
    assert data["entity"] == %{"type" => "payment", "id" => "payment-123"}
    assert data["last_event"]["id"] == "C"
  end

  test "asks the event-store for this entity, only from the key's source", %{conn: conn, key: key} do
    stub_event_store(200, state_answer())

    conn
    |> get_as(@path <> "?at=2026-12-12T10:07:00Z&known_at=2026-12-12T11:00:00Z&limit=9", key)
    |> json_response(200)

    assert_received {:event_store_called, "/internal/v1/entities/payment/payment-123/state",
                     query}

    assert query == %{
             "source" => "payment-service",
             "at" => "2026-12-12T10:07:00Z",
             "known_at" => "2026-12-12T11:00:00Z"
           }
  end

  test "another service's source is a 403, and the event-store is not asked", %{
    conn: conn,
    key: key
  } do
    stub_event_store(200, state_answer())

    conn = get_as(conn, @path <> "?source=user-service", key)

    assert %{"error" => %{"code" => "source_mismatch"}} = json_response(conn, 403)
    refute_received {:event_store_called, _, _}
  end

  test "an entity without events is a 404 not_found, with its own message", %{
    conn: conn,
    key: key
  } do
    stub_event_store(404, %{
      "error" => %{"code" => "not_found", "message" => "no events for this entity"}
    })

    body = conn |> get_as(@path, key) |> json_response(404)

    assert %{
             "error" => %{
               "code" => "not_found",
               "message" => "no events for this entity",
               "details" => %{}
             }
           } = body
  end

  test "a query the event-store refuses is a 422 with its fields", %{conn: conn, key: key} do
    stub_event_store(422, %{
      "error" => %{
        "code" => "invalid_query",
        "message" => "m",
        "details" => %{
          "fields" => [%{"field" => "at", "reason" => "must be an ISO-8601 UTC timestamp"}]
        }
      }
    })

    body = conn |> get_as(@path <> "?at=yesterday", key) |> json_response(422)

    assert %{
             "error" => %{
               "code" => "invalid_query",
               "details" => %{"fields" => [%{"field" => "at"}]}
             }
           } = body
  end

  test "too many events is a 422 too_many_events with the limit, not truncated", %{
    conn: conn,
    key: key
  } do
    stub_event_store(422, %{
      "error" => %{
        "code" => "too_many_events",
        "message" => "m",
        "details" => %{"limit" => 10_000, "found" => 10_001, "internal" => "x"}
      }
    })

    body = conn |> get_as(@path, key) |> json_response(422)

    assert %{
             "error" => %{
               "code" => "too_many_events",
               "details" => %{"limit" => 10_000, "found" => 10_001} = details
             }
           } = body

    assert Map.keys(details) |> Enum.sort() == ["found", "limit"]
  end

  test "a down event-store is a 503 that says nothing about why", %{conn: conn, key: key} do
    stub_event_store(500, %{"error" => %{"code" => "datomic_exploded", "message" => "secret"}})

    conn = get_as(conn, @path, key)

    assert %{"error" => %{"code" => "service_unavailable"}} = body = json_response(conn, 503)
    refute inspect(body) =~ "secret"
  end
end
