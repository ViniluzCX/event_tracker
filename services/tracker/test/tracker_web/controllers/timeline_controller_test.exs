defmodule TrackerWeb.TimelineControllerTest do
  use TrackerWeb.ConnCase, async: true

  alias Tracker.Accounts

  @moduletag :capture_log

  setup do
    {:ok, _api_key, key} = Accounts.create_api_key("payment-service")
    %{key: key}
  end

  defp get_as(conn, path, key) do
    conn |> put_req_header("authorization", "Bearer " <> key) |> get(path)
  end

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

  test "needs an API key", %{conn: conn} do
    assert conn |> get(~p"/api/v1/entities/payment/payment-123/timeline") |> json_response(401)
  end

  test "gives the entity's events and the cursor as they are", %{conn: conn, key: key} do
    stub_event_store(200, %{
      "items" => [%{"id" => "01"}, %{"id" => "02"}],
      "next_cursor" => "next"
    })

    body =
      conn |> get_as(~p"/api/v1/entities/payment/payment-123/timeline", key) |> json_response(200)

    assert %{"items" => [%{"id" => "01"}, %{"id" => "02"}], "next_cursor" => "next"} = body
  end

  test "asks for that entity, only from the key's source, with the paging options", %{
    conn: conn,
    key: key
  } do
    stub_event_store(200, %{"items" => [], "next_cursor" => nil})

    conn
    |> get_as(
      ~p"/api/v1/entities/payment/payment-123/timeline?limit=2&order=desc&type=ignored",
      key
    )
    |> json_response(200)

    assert_received {:event_store_called, "/internal/v1/entities/payment/payment-123/events",
                     query}

    assert query == %{"source" => "payment-service", "limit" => "2", "order" => "desc"}
  end

  test "an entity with no events is an empty page, not a 404", %{conn: conn, key: key} do
    stub_event_store(200, %{"items" => [], "next_cursor" => nil})

    assert %{"items" => [], "next_cursor" => nil} =
             conn
             |> get_as(~p"/api/v1/entities/payment/ghost/timeline", key)
             |> json_response(200)
  end

  test "another service's source is a 403 and nothing is asked of the event-store", %{
    conn: conn,
    key: key
  } do
    stub_event_store(200, %{"items" => [], "next_cursor" => nil})

    conn =
      get_as(conn, ~p"/api/v1/entities/payment/payment-123/timeline?source=user-service", key)

    assert %{"error" => %{"code" => "source_mismatch"}} = json_response(conn, 403)
    refute_received {:event_store_called, _, _}
  end

  test "a refused query is a 422 and a down event-store is a 503", %{conn: conn, key: key} do
    stub_event_store(422, %{
      "error" => %{
        "code" => "invalid_query",
        "message" => "m",
        "details" => %{"fields" => [%{"field" => "cursor"}]}
      }
    })

    assert %{"error" => %{"code" => "invalid_query"}} =
             conn |> get_as(~p"/api/v1/entities/t/i/timeline?cursor=x", key) |> json_response(422)

    stub_event_store(503, %{"error" => %{"code" => "x", "message" => "m"}})

    assert %{"error" => %{"code" => "service_unavailable"}} =
             conn |> get_as(~p"/api/v1/entities/t/i/timeline", key) |> json_response(503)
  end
end
