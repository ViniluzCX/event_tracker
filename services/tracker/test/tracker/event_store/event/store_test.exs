defmodule Tracker.EventStore.Event.StoreTest do
  use ExUnit.Case, async: true

  alias Tracker.EventStore

  @token "test-internal-token"
  @ulid "01J9Z3K8M2Q4R6T8V0WXYZ1234"

  defp body do
    %{
      "id" => @ulid,
      "event" => "payment.completed",
      "source" => "payment-service",
      "entity" => %{"type" => "payment", "id" => "payment-123"},
      "occurred_at" => "2026-12-12T10:30:00Z",
      "received_at" => "2026-12-12T10:30:02.456Z",
      "properties" => %{"amount" => 15_000},
      "metadata" => %{},
      "payload_hash" => "sha256:" <> String.duplicate("a", 64)
    }
  end

  # Makes the event-store answer with `status` and a JSON body.
  defp stub_answer(status, json) do
    Req.Test.stub(Tracker.EventStore, fn conn ->
      conn |> Plug.Conn.put_status(status) |> Req.Test.json(json)
    end)
  end

  defp stored_answer(at \\ "2026-12-12T10:30:07.123Z") do
    %{"status" => "created", "event" => %{"key" => "payment-service:#{@ulid}", "stored_at" => at}}
  end

  defp error_answer(code, message),
    do: %{"error" => %{"code" => code, "message" => message, "details" => %{}}}

  describe "the request" do
    test "is a PUT to the event's own path, with the internal token and the event as JSON" do
      test_pid = self()

      Req.Test.stub(Tracker.EventStore, fn conn ->
        {:ok, raw, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:request, conn, raw})
        conn |> Plug.Conn.put_status(201) |> Req.Test.json(stored_answer())
      end)

      assert {:ok, _} = EventStore.store_event(body())

      assert_received {:request, conn, raw}
      assert conn.method == "PUT"
      assert conn.request_path == "/internal/v1/events/payment-service/#{@ulid}"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer " <> @token]
      assert [content_type] = Plug.Conn.get_req_header(conn, "content-type")
      assert content_type =~ "application/json"
      assert Jason.decode!(raw) == body()
    end

    test "carries the request id it is given, so both services log the same one" do
      test_pid = self()

      Req.Test.stub(Tracker.EventStore, fn conn ->
        send(test_pid, {:request_id, Plug.Conn.get_req_header(conn, "x-request-id")})
        conn |> Plug.Conn.put_status(201) |> Req.Test.json(stored_answer())
      end)

      EventStore.store_event(body(), request_id: "inbox-abc.123")

      assert_received {:request_id, ["inbox-abc.123"]}
    end

    test "makes up a request id that the event-store accepts when none is given" do
      test_pid = self()

      Req.Test.stub(Tracker.EventStore, fn conn ->
        send(test_pid, {:request_id, Plug.Conn.get_req_header(conn, "x-request-id")})
        conn |> Plug.Conn.put_status(201) |> Req.Test.json(stored_answer())
      end)

      EventStore.store_event(body())

      assert_received {:request_id, [request_id]}
      # the event-store only echoes ids of 1 to 128 characters of [A-Za-z0-9._-]
      assert request_id =~ ~r/\A[A-Za-z0-9._-]{1,128}\z/
    end

    test "is made once: Req does not retry on its own, Oban does" do
      test_pid = self()

      Req.Test.stub(Tracker.EventStore, fn conn ->
        send(test_pid, :called)

        conn
        |> Plug.Conn.put_status(503)
        |> Req.Test.json(error_answer("datomic_unavailable", "down"))
      end)

      EventStore.store_event(body())

      assert_received :called
      refute_received :called
    end
  end

  describe "a stored event" do
    test "201 is created, with the instant the event-store recorded" do
      stub_answer(201, stored_answer("2026-12-12T10:30:07.123Z"))

      assert {:ok, %{outcome: :created, stored_at: stored_at}} = EventStore.store_event(body())
      assert DateTime.compare(stored_at, ~U[2026-12-12 10:30:07.123Z]) == :eq
    end

    test "200 is already stored: it counts as stored too" do
      stub_answer(200, stored_answer("2026-12-12T10:30:07Z"))

      assert {:ok, %{outcome: :already_stored, stored_at: ~U[2026-12-12 10:30:07Z]}} =
               EventStore.store_event(body())
    end

    test "a success that cannot be read is retried: storing is idempotent" do
      for answer <- [
            %{},
            %{"event" => %{}},
            %{"event" => %{"stored_at" => "yesterday"}},
            %{"event" => %{"stored_at" => 5}}
          ] do
        stub_answer(201, answer)

        assert {:error, {:retry, %{"code" => "unexpected_response"}}} =
                 EventStore.store_event(body())
      end
    end
  end

  describe "an answer that retrying cannot change is permanent" do
    test "409: the same key holds a different payload" do
      stub_answer(
        409,
        error_answer("payload_conflict", "event key already stored with a different payload")
      )

      assert {:error, {:permanent, error}} = EventStore.store_event(body())

      assert error == %{
               "status" => 409,
               "code" => "payload_conflict",
               "message" => "event key already stored with a different payload"
             }
    end

    test "422: the event does not match the contract" do
      stub_answer(422, error_answer("invalid_event", "body does not match the contract"))

      assert {:error, {:permanent, %{"status" => 422, "code" => "invalid_event"}}} =
               EventStore.store_event(body())
    end

    test "any other 4xx: the event-store understood and refused" do
      for status <- [400, 404, 405, 410, 413, 418] do
        stub_answer(status, error_answer("whatever", "no"))

        assert {:error, {:permanent, %{"status" => ^status}}} = EventStore.store_event(body()),
               "#{status}"
      end
    end
  end

  describe "an answer that may change on its own is retried" do
    test "5xx: the event-store or Datomic failed" do
      for status <- [500, 502, 503, 504, 599] do
        stub_answer(status, error_answer("internal_error", "unexpected error"))

        assert {:error, {:retry, %{"status" => ^status}}} = EventStore.store_event(body()),
               "#{status}"
      end
    end

    test "401 and 403: a wrong internal token is configuration, and a redeploy can fix it" do
      for status <- [401, 403] do
        stub_answer(status, error_answer("unauthorized", "missing or invalid internal token"))

        assert {:error, {:retry, %{"status" => ^status, "code" => "unauthorized"}}} =
                 EventStore.store_event(body())
      end
    end

    test "408 and 429 ask for another attempt" do
      for status <- [408, 429] do
        stub_answer(status, error_answer("slow_down", "later"))

        assert {:error, {:retry, %{"status" => ^status}}} = EventStore.store_event(body())
      end
    end

    test "a redirect or anything below 400 that is not a stored answer" do
      for status <- [204, 301, 302, 304] do
        stub_answer(status, %{})

        assert {:error, {:retry, %{"status" => ^status}}} = EventStore.store_event(body()),
               "#{status}"
      end
    end

    test "the event-store cannot be reached" do
      for reason <- [:econnrefused, :timeout, :closed, :nxdomain] do
        Req.Test.stub(Tracker.EventStore, &Req.Test.transport_error(&1, reason))

        assert {:error, {:retry, %{"code" => "transport_error", "message" => message}}} =
                 EventStore.store_event(body())

        assert is_binary(message) and message != ""
      end
    end
  end

  describe "what is kept from an error answer" do
    test "only the status, the code and a short message" do
      stub_answer(
        422,
        %{
          "error" => %{
            "code" => "invalid_event",
            "message" => "bad",
            "details" => %{
              "fields" => [%{"field" => "properties", "reason" => "secret-ish detail"}]
            }
          }
        }
      )

      assert {:error, {:permanent, error}} = EventStore.store_event(body())

      assert Map.keys(error) |> Enum.sort() == ["code", "message", "status"]
    end

    test "a long message is cut" do
      stub_answer(422, error_answer("invalid_event", String.duplicate("x", 5_000)))

      assert {:error, {:permanent, %{"message" => message}}} = EventStore.store_event(body())
      assert String.length(message) == 200
    end

    test "a body that is not the contract's error becomes a generic message" do
      for answer <- [%{}, %{"error" => "text"}, %{"error" => %{"code" => 5}}, "<html>oops</html>"] do
        Req.Test.stub(Tracker.EventStore, fn conn ->
          conn
          |> Plug.Conn.put_status(502)
          |> Req.Test.text(if is_binary(answer), do: answer, else: Jason.encode!(answer))
        end)

        assert {:error,
                {:retry,
                 %{"status" => 502, "code" => "unexpected_response", "message" => message}}} =
                 EventStore.store_event(body())

        refute message =~ "oops"
      end
    end

    test "the internal token never ends up in an error" do
      stub_answer(401, error_answer("unauthorized", "missing or invalid internal token"))
      assert {:error, {:retry, error}} = EventStore.store_event(body())
      refute inspect(error) =~ @token

      Req.Test.stub(Tracker.EventStore, &Req.Test.transport_error(&1, :econnrefused))
      assert {:error, {:retry, error}} = EventStore.store_event(body())
      refute inspect(error) =~ @token
    end
  end
end
