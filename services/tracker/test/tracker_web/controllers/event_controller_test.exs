defmodule TrackerWeb.EventControllerTest do
  use TrackerWeb.ConnCase, async: true
  use Oban.Testing, repo: Tracker.Repo

  alias Tracker.Accounts
  alias Tracker.Inbox.Event
  alias Tracker.Ingestion.Ulid
  alias Tracker.Repo
  alias Tracker.Workers.StoreEvent

  @ulid "01J9Z3K8M2Q4R6T8V0WXYZ1234"
  @max_body_bytes 65_536

  setup do
    {:ok, api_key, key} = Accounts.create_api_key("payment-service")
    %{api_key: api_key, key: key}
  end

  defp event_body(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => @ulid,
        "event" => "payment.completed",
        "entity" => %{"type" => "payment", "id" => "payment-123"},
        "timestamp" => "2026-12-12T10:30:00Z",
        "properties" => %{"amount" => 15_000}
      },
      overrides
    )
  end

  defp post_raw(conn, raw_body, key, content_type \\ "application/json") do
    conn
    |> put_req_header("authorization", "Bearer " <> key)
    |> put_req_header("content-type", content_type)
    |> post(~p"/api/v1/events", raw_body)
  end

  defp post_event(conn, body, key), do: post_raw(conn, Jason.encode!(body), key)

  # Errors raised by the framework (bad JSON, body too large...) are rendered by the
  # endpoint. assert_error_sent returns exactly what the client would receive.
  defp assert_json_error(status, fun) do
    {^status, headers, body} = assert_error_sent(status, fun)
    {headers, Jason.decode!(body)}
  end

  defp stored_events, do: Repo.all(Event)
  defp enqueued_store_jobs, do: all_enqueued(worker: StoreEvent)

  # A valid event, as JSON, padded with trailing spaces to exactly `size` bytes.
  defp json_padded_to(size) do
    json = Jason.encode!(event_body())
    json <> String.duplicate(" ", size - byte_size(json))
  end

  describe "a new event" do
    test "is accepted with 202 and told which id it has", %{conn: conn, key: key} do
      conn = post_event(conn, event_body(), key)

      assert %{"data" => data} = json_response(conn, 202)
      assert data["id"] == @ulid
      assert data["source"] == "payment-service"
      assert data["status"] == "received"
      assert data["id_generated"] == false
      assert data["received_at"] =~ ~r/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{3})?Z\z/
    end

    test "is stored in the inbox with its job queued, together", %{conn: conn, key: key} do
      post_event(conn, event_body(), key)

      assert [row] = stored_events()
      assert row.event_id == @ulid
      assert row.status == :received
      assert row.payload_hash =~ ~r/\Asha256:[0-9a-f]{64}\z/
      assert [job] = enqueued_store_jobs()
      assert job.args == %{"inbox_id" => row.id}
    end

    test "the source comes from the key, never from the body", %{conn: conn, key: key} do
      post_event(conn, event_body(), key)

      assert [%{source: "payment-service", payload: payload}] = stored_events()
      assert payload["source"] == "payment-service"
    end

    test "answers as JSON", %{conn: conn, key: key} do
      conn = post_event(conn, event_body(), key)

      assert [content_type] = get_resp_header(conn, "content-type")
      assert content_type =~ "application/json"
    end
  end

  describe "an event without an id" do
    test "gets one from the server, which the response states", %{conn: conn, key: key} do
      conn = post_event(conn, Map.delete(event_body(), "id"), key)

      assert %{"data" => %{"id" => id, "id_generated" => true}} = json_response(conn, 202)
      assert Ulid.well_formed?(id)
    end

    test "the id returned is the one stored, so the event can be found later", %{
      conn: conn,
      key: key
    } do
      conn = post_event(conn, Map.delete(event_body(), "id"), key)

      %{"data" => %{"id" => id}} = json_response(conn, 202)

      assert [%{event_id: ^id, payload: %{"id" => ^id}}] = stored_events()
    end

    test "the id takes its time from the event's timestamp", %{conn: conn, key: key} do
      body = Map.delete(event_body(%{"timestamp" => "2026-12-12T10:30:00Z"}), "id")
      conn = post_event(conn, body, key)

      %{"data" => %{"id" => id}} = json_response(conn, 202)

      # computed independently (Python), not by this code
      assert String.slice(id, 0, 10) == "01M9MWTV20"
    end

    test "each request gets a new id: nothing says it is a retry", %{conn: conn, key: key} do
      body = Map.delete(event_body(), "id")

      first = conn |> post_event(body, key) |> json_response(202)
      second = build_conn() |> post_event(body, key) |> json_response(202)

      refute first["data"]["id"] == second["data"]["id"]
      assert length(stored_events()) == 2
      assert length(enqueued_store_jobs()) == 2
    end
  end

  describe "the same event again" do
    test "is 200 with the same id, and nothing new is written", %{conn: conn, key: key} do
      first = conn |> post_event(event_body(), key) |> json_response(202)
      again = build_conn() |> post_event(event_body(), key) |> json_response(200)

      assert again["data"]["id"] == first["data"]["id"]
      assert again["data"]["received_at"] == first["data"]["received_at"]
      assert again["data"]["id_generated"] == false
      assert length(stored_events()) == 1
      assert length(enqueued_store_jobs()) == 1
    end

    test "reports the current status", %{conn: conn, key: key} do
      post_event(conn, event_body(), key)
      Repo.update_all(Event, set: [status: :stored, stored_at: DateTime.utc_now()])

      again = build_conn() |> post_event(event_body(), key) |> json_response(200)

      assert again["data"]["status"] == "stored"
    end

    test "is recognized however the client wrote it", %{conn: conn, key: key} do
      first = event_body(%{"timestamp" => "2026-12-12T10:30:00Z", "properties" => %{"a" => 1.0}})

      second =
        event_body(%{"timestamp" => "2026-12-12T07:30:00-03:00", "properties" => %{"a" => 1}})

      post_event(conn, first, key)
      again = build_conn() |> post_event(second, key)

      assert json_response(again, 200)["data"]["id"] == @ulid
    end

    test "does not hand back the payload or its hash", %{conn: conn, key: key} do
      post_event(conn, event_body(), key)
      again = build_conn() |> post_event(event_body(), key)

      body = response(again, 200)
      refute body =~ "sha256"
      refute body =~ "15000"
    end
  end

  describe "the same id with another payload" do
    test "is 409 and the stored event is untouched", %{conn: conn, key: key} do
      post_event(conn, event_body(), key)

      conflict =
        build_conn() |> post_event(event_body(%{"properties" => %{"amount" => 99}}), key)

      assert json_response(conflict, 409)["error"]["code"] == "payload_conflict"
      assert json_response(conflict, 409)["error"]["details"] == %{"id" => @ulid}
      assert [%{payload: %{"properties" => %{"amount" => 15_000}}}] = stored_events()
      assert length(enqueued_store_jobs()) == 1
    end
  end

  describe "the source in the body" do
    test "may repeat the key's source", %{conn: conn, key: key} do
      conn = post_event(conn, event_body(%{"source" => "payment-service"}), key)

      assert json_response(conn, 202)["data"]["source"] == "payment-service"
    end

    test "must not name another source: 403", %{conn: conn, key: key} do
      conn = post_event(conn, event_body(%{"source" => "user-service"}), key)

      assert json_response(conn, 403)["error"]["code"] == "source_mismatch"
      assert stored_events() == []
      assert enqueued_store_jobs() == []
    end
  end

  describe "a body that breaks the contract" do
    test "is 422 and lists every problem", %{conn: conn, key: key} do
      body =
        event_body(%{"event" => "Not Valid", "timestamp" => "2026-12-12T10:30:00", "extra" => 1})

      conn = post_event(conn, body, key)

      assert %{"error" => %{"code" => "invalid_event", "details" => %{"fields" => fields}}} =
               json_response(conn, 422)

      assert fields |> Enum.map(& &1["field"]) |> Enum.sort() == ["event", "extra", "timestamp"]
      assert Enum.all?(fields, &is_binary(&1["reason"]))
    end

    test "a timestamp without an offset is refused", %{conn: conn, key: key} do
      conn = post_event(conn, event_body(%{"timestamp" => "2026-12-12T10:30:00"}), key)

      assert [%{"field" => "timestamp"}] = json_response(conn, 422)["error"]["details"]["fields"]
    end

    test "properties over 4096 serialized characters are refused", %{conn: conn, key: key} do
      big = %{"k" => String.duplicate("x", 5000)}
      conn = post_event(conn, event_body(%{"properties" => big}), key)

      assert [%{"field" => "properties"}] = json_response(conn, 422)["error"]["details"]["fields"]
    end

    test "nothing invalid is stored", %{conn: conn, key: key} do
      post_event(conn, event_body(%{"event" => "bad"}), key)

      assert stored_events() == []
      assert enqueued_store_jobs() == []
    end

    test "a JSON body that is not an object is refused as a whole", %{key: key} do
      for raw <- ["[1, 2, 3]", "\"text\"", "42", "null", "true"] do
        conn = post_raw(build_conn(), raw, key)

        assert json_response(conn, 422)["error"]["details"]["fields"] ==
                 [%{"field" => "$", "reason" => "body must be a JSON object"}],
               raw
      end
    end

    test "an empty object lists the required fields", %{conn: conn, key: key} do
      conn = post_event(conn, %{}, key)

      fields = json_response(conn, 422)["error"]["details"]["fields"]
      assert fields |> Enum.map(& &1["field"]) |> Enum.sort() == ["entity", "event", "timestamp"]
    end
  end

  describe "the request itself" do
    test "malformed JSON is 400", %{conn: conn, key: key} do
      {_headers, body} = assert_json_error(400, fn -> post_raw(conn, "{not json", key) end)

      assert body["error"]["code"] == "invalid_json"
    end

    test "another content type is 415", %{key: key} do
      types = [
        "text/plain",
        "application/x-www-form-urlencoded",
        "multipart/form-data; boundary=x"
      ]

      for type <- types do
        {_headers, body} =
          assert_json_error(415, fn -> post_raw(build_conn(), "event=x", key, type) end)

        assert body["error"]["code"] == "unsupported_media_type", type
      end
    end

    test "a client that accepts only HTML gets 406 in the API's error shape", %{conn: conn} do
      {_headers, body} =
        assert_json_error(406, fn ->
          conn |> put_req_header("accept", "text/html") |> get(~p"/api/v1/health")
        end)

      assert body["error"]["code"] == "not_acceptable"
    end

    test "an unknown route is 404 in the API's error shape", %{conn: conn, key: key} do
      conn = conn |> put_req_header("authorization", "Bearer " <> key) |> get("/api/v1/nope")

      assert json_response(conn, 404) == %{
               "error" => %{
                 "code" => "not_found",
                 "message" => "route not found",
                 "details" => %{}
               }
             }
    end
  end

  describe "the body size limit" do
    test "a body of exactly 64 KB is read and accepted", %{conn: conn, key: key} do
      raw = json_padded_to(@max_body_bytes)
      assert byte_size(raw) == @max_body_bytes

      conn = post_raw(conn, raw, key)

      assert json_response(conn, 202)["data"]["id"] == @ulid
    end

    test "one byte more is 413", %{conn: conn, key: key} do
      raw = json_padded_to(@max_body_bytes + 1)

      {_headers, body} = assert_json_error(413, fn -> post_raw(conn, raw, key) end)

      assert body["error"]["code"] == "payload_too_large"
      assert stored_events() == []
    end

    test "the limit applies before decoding: an oversized body that is not JSON is 413, not 400",
         %{conn: conn, key: key} do
      {_headers, body} =
        assert_json_error(413, fn ->
          post_raw(conn, String.duplicate("x", @max_body_bytes + 1), key)
        end)

      assert body["error"]["code"] == "payload_too_large"
    end

    test "a very large body is 413 too, and is not stored", %{conn: conn, key: key} do
      {_headers, body} =
        assert_json_error(413, fn ->
          post_raw(conn, String.duplicate(" ", 5_000_000) <> "{}", key)
        end)

      assert body["error"]["code"] == "payload_too_large"
      assert stored_events() == []
    end

    test "a client without a valid key is told 401, not 413: its body is never read", %{
      conn: conn
    } do
      huge = String.duplicate("x", @max_body_bytes * 10)
      conn = post_raw(conn, huge, "etk_" <> String.duplicate("A", 43))

      assert json_response(conn, 401)["error"]["code"] == "unauthorized"
    end
  end

  describe "authentication" do
    test "no key is 401", %{conn: conn} do
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/v1/events", Jason.encode!(event_body()))

      assert json_response(conn, 401)["error"]["code"] == "unauthorized"
      assert stored_events() == []
    end

    test "a revoked key is 401", %{conn: conn, key: key, api_key: api_key} do
      {:ok, _} = Accounts.revoke_api_key(api_key.id)

      conn = post_event(conn, event_body(), key)

      assert json_response(conn, 401)["error"]["code"] == "unauthorized"
      assert stored_events() == []
    end

    test "the health check needs no key", %{conn: conn} do
      assert conn |> get(~p"/api/v1/health") |> json_response(200)
    end
  end

  describe "every response" do
    test "carries an X-Request-Id, errors included", %{conn: conn, key: key} do
      plain = [
        post_event(conn, event_body(), key),
        post_event(build_conn(), event_body(), key),
        post_event(build_conn(), event_body(%{"event" => "bad"}), key),
        post_event(build_conn(), event_body(), "etk_" <> String.duplicate("A", 43)),
        get(build_conn(), "/api/v1/nope")
      ]

      rendered_by_the_endpoint = [
        assert_error_sent(400, fn -> post_raw(build_conn(), "{nope", key) end),
        assert_error_sent(413, fn ->
          post_raw(build_conn(), String.duplicate("x", @max_body_bytes + 1), key)
        end)
      ]

      all_headers =
        Enum.map(plain, & &1.resp_headers) ++
          for {_status, headers, _body} <- rendered_by_the_endpoint, do: headers

      for headers <- all_headers do
        assert {"x-request-id", request_id} = List.keyfind(headers, "x-request-id", 0)
        assert byte_size(request_id) > 10
      end
    end

    test "echoes a request id sent by the client", %{conn: conn, key: key} do
      conn =
        conn
        |> put_req_header("x-request-id", "trace-from-client-0001")
        |> post_event(event_body(), key)

      assert get_resp_header(conn, "x-request-id") == ["trace-from-client-0001"]
    end
  end
end
