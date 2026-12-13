defmodule TrackerWeb.EventControllerReadTest do
  use TrackerWeb.ConnCase, async: true

  import Tracker.InboxFixtures

  alias Tracker.Accounts

  @moduletag :capture_log

  setup do
    {:ok, _api_key, key} = Accounts.create_api_key("payment-service")
    %{key: key}
  end

  defp get_as(conn, path, key) do
    conn |> put_req_header("authorization", "Bearer " <> key) |> get(path)
  end

  defp stub_event_store(status, json, test_pid \\ self()) do
    Req.Test.stub(Tracker.EventStore, fn conn ->
      send(
        test_pid,
        {:event_store_called, conn.request_path, URI.decode_query(conn.query_string)}
      )

      conn |> Plug.Conn.put_status(status) |> Req.Test.json(json)
    end)
  end

  defp not_found, do: %{"error" => %{"code" => "not_found", "message" => "no such event"}}

  defp record(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => "01J9Z3K8M2Q4R6T8V0WXYZ1234",
        "event" => "payment.completed",
        "source" => "payment-service",
        "entity" => %{"type" => "payment", "id" => "payment-123"},
        "occurred_at" => "2026-12-12T10:30:00Z",
        "received_at" => "2026-12-12T10:30:02Z",
        "stored_at" => "2026-12-12T10:30:07Z",
        "properties" => %{"amount" => 15_000},
        "metadata" => %{},
        "payload_hash" => "sha256:" <> String.duplicate("a", 64)
      },
      overrides
    )
  end

  describe "GET /api/v1/events/:id" do
    test "needs an API key", %{conn: conn} do
      conn = get(conn, ~p"/api/v1/events/01J9Z3K8M2Q4R6T8V0WXYZ1234")

      assert %{"error" => %{"code" => "unauthorized"}} = json_response(conn, 401)
    end

    test "a stored event: 200 with the record and status stored", %{conn: conn, key: key} do
      stub_event_store(200, record())

      body =
        conn |> get_as(~p"/api/v1/events/01J9Z3K8M2Q4R6T8V0WXYZ1234", key) |> json_response(200)

      assert %{
               "data" => %{
                 "status" => "stored",
                 "event" => "payment.completed",
                 "stored_at" => "2026-12-12T10:30:07Z"
               }
             } = body

      assert_received {:event_store_called,
                       "/internal/v1/events/payment-service/01J9Z3K8M2Q4R6T8V0WXYZ1234", _}
    end

    test "an event still waiting: 200, received, stored_at null, no error", %{
      conn: conn,
      key: key
    } do
      event = create_event!()
      stub_event_store(404, not_found())

      %{"data" => data} =
        conn |> get_as(~p"/api/v1/events/#{event.event_id}", key) |> json_response(200)

      assert data["status"] == "received"
      assert data["id"] == event.event_id
      assert data["stored_at"] == nil
      assert is_binary(data["received_at"])
      refute Map.has_key?(data, "last_error")
    end

    test "a failed event: 200, failed, with the reason", %{conn: conn, key: key} do
      event = create_event!() |> make_failed!()
      stub_event_store(404, not_found())

      %{"data" => data} =
        conn |> get_as(~p"/api/v1/events/#{event.event_id}", key) |> json_response(200)

      assert data["status"] == "failed"
      assert %{"code" => "payload_conflict", "status" => 409} = data["last_error"]
    end

    test "a dead event: 200, dead, with the reason", %{conn: conn, key: key} do
      event = create_event!() |> make_dead!()
      stub_event_store(404, not_found())

      %{"data" => data} =
        conn |> get_as(~p"/api/v1/events/#{event.event_id}", key) |> json_response(200)

      assert data["status"] == "dead"
      assert %{"code" => "datomic_unavailable"} = data["last_error"]
    end

    test "an unknown event: 404 in the API's error shape", %{conn: conn, key: key} do
      stub_event_store(404, not_found())

      body = conn |> get_as(~p"/api/v1/events/01NOPE", key) |> json_response(404)

      assert %{"error" => %{"code" => "not_found", "message" => _, "details" => %{}}} = body
    end

    test "another service's event is a 404, even while pending", %{conn: conn, key: key} do
      event = create_event_from!("user-service")
      stub_event_store(404, not_found())

      assert conn |> get_as(~p"/api/v1/events/#{event.event_id}", key) |> json_response(404)
    end

    test "the event-store being down is a 503 that says nothing about why", %{
      conn: conn,
      key: key
    } do
      stub_event_store(500, %{
        "error" => %{"code" => "datomic_exploded", "message" => "secret detail"}
      })

      conn = get_as(conn, ~p"/api/v1/events/01J9Z3K8M2Q4R6T8V0WXYZ1234", key)

      assert %{"error" => %{"code" => "service_unavailable"}} = body = json_response(conn, 503)
      refute inspect(body) =~ "secret"
      refute inspect(body) =~ "datomic"
    end
  end

  describe "GET /api/v1/events" do
    test "needs an API key", %{conn: conn} do
      assert conn |> get(~p"/api/v1/events") |> json_response(401)
    end

    test "gives the event-store's items and cursor as they are", %{conn: conn, key: key} do
      stub_event_store(200, %{"items" => [record()], "next_cursor" => "abc"})

      body = conn |> get_as(~p"/api/v1/events", key) |> json_response(200)

      assert %{"items" => [%{"id" => "01J9Z3K8M2Q4R6T8V0WXYZ1234"}], "next_cursor" => "abc"} =
               body

      assert Map.keys(body) |> Enum.sort() == ["items", "next_cursor"]
    end

    test "only asks for the key's own events, and passes the filters on", %{conn: conn, key: key} do
      stub_event_store(200, %{"items" => [], "next_cursor" => nil})

      conn
      |> get_as(~p"/api/v1/events?type=payment.completed&limit=5&order=asc&cursor=abc", key)
      |> json_response(200)

      assert_received {:event_store_called, "/internal/v1/events", query}

      assert query == %{
               "source" => "payment-service",
               "type" => "payment.completed",
               "limit" => "5",
               "order" => "asc",
               "cursor" => "abc"
             }
    end

    test "asking for another service's events is a 403, and the event-store is not asked", %{
      conn: conn,
      key: key
    } do
      stub_event_store(200, %{"items" => [], "next_cursor" => nil})

      conn = get_as(conn, ~p"/api/v1/events?source=user-service", key)

      assert %{"error" => %{"code" => "source_mismatch"}} = json_response(conn, 403)
      refute_received {:event_store_called, _, _}
    end

    test "naming one's own source is fine", %{conn: conn, key: key} do
      stub_event_store(200, %{"items" => [], "next_cursor" => nil})

      assert conn |> get_as(~p"/api/v1/events?source=payment-service", key) |> json_response(200)
    end

    test "a query the event-store refuses is a 422 with its fields", %{conn: conn, key: key} do
      stub_event_store(422, %{
        "error" => %{
          "code" => "invalid_query",
          "message" => "m",
          "details" => %{
            "fields" => [%{"field" => "limit", "reason" => "must be between 1 and 200"}]
          }
        }
      })

      body = conn |> get_as(~p"/api/v1/events?limit=9999", key) |> json_response(422)

      assert %{
               "error" => %{
                 "code" => "invalid_query",
                 "details" => %{"fields" => [%{"field" => "limit"}]}
               }
             } = body
    end

    test "the event-store being down is a 503", %{conn: conn, key: key} do
      Req.Test.stub(Tracker.EventStore, &Req.Test.transport_error(&1, :econnrefused))

      assert %{"error" => %{"code" => "service_unavailable"}} =
               conn |> get_as(~p"/api/v1/events", key) |> json_response(503)
    end
  end
end
