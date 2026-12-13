defmodule Tracker.Workers.StoreEventTest do
  use Tracker.DataCase, async: true
  use Oban.Testing, repo: Tracker.Repo

  # The worker logs its warnings on purpose; keep them out of the test output.
  @moduletag :capture_log

  import ExUnit.CaptureLog

  alias Tracker.Inbox
  alias Tracker.Ingestion.EventParams
  alias Tracker.Workers.StoreEvent

  @ulid "01J9Z3K8M2Q4R6T8V0WXYZ1234"
  @stored_at "2026-12-12T10:30:07.123Z"

  defp create_event!(overrides \\ %{}) do
    body =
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

    {:ok, parsed} = EventParams.validate_and_normalize(body, "payment-service")
    {:created, event} = Inbox.find_or_create_event(parsed, ~U[2026-12-12 10:30:02.456Z])
    event
  end

  defp run(event, opts \\ []), do: perform_job(StoreEvent, %{inbox_id: event.id}, opts)

  defp stub_answer(status, json) do
    Req.Test.stub(Tracker.EventStore, fn conn ->
      conn |> Plug.Conn.put_status(status) |> Req.Test.json(json)
    end)
  end

  defp stored(outcome \\ "created"),
    do: %{
      "status" => outcome,
      "event" => %{"key" => "payment-service:#{@ulid}", "stored_at" => @stored_at}
    }

  defp error_answer(code, message),
    do: %{"error" => %{"code" => code, "message" => message, "details" => %{}}}

  # Fails the test if the event-store is called at all.
  defp stub_no_calls do
    Req.Test.stub(Tracker.EventStore, fn _conn -> flunk("the event-store must not be called") end)
  end

  defp reload(event), do: Repo.reload!(event)

  describe "an event the event-store accepts" do
    test "is stored: the job is done and the inbox says when it was stored" do
      event = create_event!()
      stub_answer(201, stored())

      assert run(event) == :ok

      stored_event = reload(event)
      assert stored_event.status == :stored
      assert DateTime.compare(stored_event.stored_at, ~U[2026-12-12 10:30:07.123Z]) == :eq
      assert stored_event.attempts == 1
      assert stored_event.last_error == nil
    end

    test "one that the event-store already had counts as stored too" do
      event = create_event!()
      stub_answer(200, stored("already_stored"))

      assert run(event) == :ok
      assert reload(event).status == :stored
    end

    test "the attempts recorded are the job's attempt number" do
      event = create_event!()
      stub_answer(201, stored())

      assert run(event, attempt: 4) == :ok
      assert reload(event).attempts == 4
    end

    test "a success clears the error left by an earlier attempt" do
      event = create_event!()
      stub_answer(503, error_answer("datomic_unavailable", "down"))
      assert {:error, _} = run(event, attempt: 1)
      assert reload(event).last_error["code"] == "datomic_unavailable"

      stub_answer(201, stored())
      assert run(event, attempt: 2) == :ok

      assert %{status: :stored, last_error: nil, attempts: 2} = reload(event)
    end
  end

  describe "the request to the event-store" do
    test "is the event-store's PUT body for this event, with the token and a request id" do
      event = create_event!()
      test_pid = self()

      Req.Test.stub(Tracker.EventStore, fn conn ->
        {:ok, raw, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:request, conn, Jason.decode!(raw)})
        conn |> Plug.Conn.put_status(201) |> Req.Test.json(stored())
      end)

      assert run(event, attempt: 2) == :ok

      assert_received {:request, conn, body}
      assert conn.method == "PUT"
      assert conn.request_path == "/internal/v1/events/payment-service/#{@ulid}"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer test-internal-token"]
      assert Plug.Conn.get_req_header(conn, "x-request-id") == ["inbox-#{event.id}-attempt-2"]

      assert body ==
               EventParams.build_event_store_put_body(
                 event.payload,
                 event.payload_hash,
                 event.received_at
               )

      assert body["occurred_at"] == "2026-12-12T10:30:00Z"
      assert body["received_at"] == "2026-12-12T10:30:02.456Z"
      assert body["source"] == "payment-service"
    end

    test "received_at is the same on every attempt, as the idempotency needs" do
      event = create_event!()
      test_pid = self()

      Req.Test.stub(Tracker.EventStore, fn conn ->
        {:ok, raw, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:received_at, Jason.decode!(raw)["received_at"]})

        conn
        |> Plug.Conn.put_status(503)
        |> Req.Test.json(error_answer("datomic_unavailable", "down"))
      end)

      for attempt <- 1..3, do: run(event, attempt: attempt)

      assert_received {:received_at, first}
      assert_received {:received_at, second}
      assert_received {:received_at, third}
      assert first == "2026-12-12T10:30:02.456Z"
      assert first == second and second == third
    end

    test "the request id of every attempt is a valid one for the event-store" do
      event = create_event!()
      test_pid = self()

      Req.Test.stub(Tracker.EventStore, fn conn ->
        send(test_pid, {:request_id, Plug.Conn.get_req_header(conn, "x-request-id")})
        conn |> Plug.Conn.put_status(201) |> Req.Test.json(stored())
      end)

      run(event, attempt: 10)

      assert_received {:request_id, [request_id]}
      assert request_id =~ ~r/\A[A-Za-z0-9._-]{1,128}\z/
    end
  end

  describe "an event the event-store refuses for good" do
    for {status, code} <- [{409, "payload_conflict"}, {422, "invalid_event"}] do
      test "#{status} makes it failed and cancels the job" do
        event = create_event!()
        stub_answer(unquote(status), error_answer(unquote(code), "refused"))

        assert {:cancel, reason} = run(event)
        assert reason =~ unquote(code)

        failed = reload(event)
        assert failed.status == :failed
        assert failed.attempts == 1

        assert %{
                 "status" => unquote(status),
                 "code" => unquote(code),
                 "message" => "refused",
                 "at" => at
               } = failed.last_error

        assert {:ok, _, _} = DateTime.from_iso8601(at)
        assert failed.stored_at == nil
      end
    end

    test "on the last attempt it is still failed, not dead: dead is for running out of retries" do
      event = create_event!()
      stub_answer(422, error_answer("invalid_event", "no"))

      assert {:cancel, _} = run(event, attempt: 10, max_attempts: 10)
      assert reload(event).status == :failed
    end
  end

  describe "an event that could not be delivered right now" do
    test "stays received for another attempt, recording the error" do
      event = create_event!()
      stub_answer(503, error_answer("datomic_unavailable", "could not reach Datomic"))

      assert {:error, reason} = run(event, attempt: 1)
      assert reason =~ "datomic_unavailable"

      pending = reload(event)
      assert pending.status == :received
      assert pending.attempts == 1
      assert %{"status" => 503, "code" => "datomic_unavailable", "at" => _} = pending.last_error
    end

    test "each attempt records its own count and error" do
      event = create_event!()

      stub_answer(503, error_answer("datomic_unavailable", "down"))
      {:error, _} = run(event, attempt: 1)

      Req.Test.stub(Tracker.EventStore, &Req.Test.transport_error(&1, :econnrefused))
      {:error, _} = run(event, attempt: 2)

      pending = reload(event)
      assert pending.attempts == 2
      assert pending.last_error["code"] == "transport_error"
    end

    test "an unreachable event-store is retried" do
      event = create_event!()
      Req.Test.stub(Tracker.EventStore, &Req.Test.transport_error(&1, :timeout))

      assert {:error, _} = run(event)
      assert reload(event).status == :received
    end

    test "a wrong internal token is retried too: it is configuration a redeploy fixes" do
      event = create_event!()
      stub_answer(401, error_answer("unauthorized", "missing or invalid internal token"))

      assert {:error, _} = run(event)
      assert reload(event).status == :received
    end

    test "when the attempts run out it is dead, and the job is cancelled" do
      event = create_event!()
      stub_answer(503, error_answer("datomic_unavailable", "down"))

      assert {:cancel, reason} = run(event, attempt: 10, max_attempts: 10)
      assert reason =~ "gave up after 10 attempts"

      dead = reload(event)
      assert dead.status == :dead
      assert dead.attempts == 10
      assert dead.last_error["code"] == "datomic_unavailable"
    end

    test "the attempt before the last is still a retry" do
      event = create_event!()
      stub_answer(503, error_answer("datomic_unavailable", "down"))

      assert {:error, _} = run(event, attempt: 9, max_attempts: 10)
      assert reload(event).status == :received
    end
  end

  describe "an event that is not waiting any more" do
    test "already stored: done, and the event-store is not called" do
      event = create_event!()

      {:ok, _} =
        Inbox.update_event_delivery(event.id, %{
          status: :stored,
          attempts: 1,
          stored_at: ~U[2026-12-12 10:31:00Z]
        })

      stub_no_calls()

      assert run(event, attempt: 2) == :ok

      assert %{status: :stored, attempts: 1} = reload(event)
    end

    test "failed or dead: the job is cancelled and the event-store is not called" do
      for {status, suffix} <- [failed: "0001", dead: "0002"] do
        event = create_event!(%{"id" => "01J9Z3K8M2Q4R6T8V0WXYZ#{suffix}"})
        {:ok, _} = Inbox.update_event_delivery(event.id, %{status: status, attempts: 1})
        stub_no_calls()

        assert {:cancel, reason} = run(event)
        assert reason =~ Atom.to_string(status)
        assert reload(event).status == status
      end
    end

    test "missing from the inbox: cancelled" do
      stub_no_calls()

      assert {:cancel, _} = perform_job(StoreEvent, %{inbox_id: Ecto.UUID.generate()})
      assert {:cancel, _} = perform_job(StoreEvent, %{inbox_id: "not-an-id"})
    end

    test "finished by another worker while this one was delivering: that result stands" do
      event = create_event!()

      Req.Test.stub(Tracker.EventStore, fn conn ->
        # Another worker records its result between our read and our write.
        {:ok, _} =
          Inbox.update_event_delivery(event.id, %{
            status: :stored,
            attempts: 3,
            stored_at: ~U[2026-12-12 10:31:00Z]
          })

        conn |> Plug.Conn.put_status(201) |> Req.Test.json(stored())
      end)

      assert run(event, attempt: 1) == :ok

      assert %{status: :stored, attempts: 3} = reload(event)
    end
  end

  describe "logging" do
    test "says what happened without the payload or the token" do
      event = create_event!()
      stub_answer(503, error_answer("datomic_unavailable", "down"))

      log = capture_log(fn -> run(event, attempt: 10, max_attempts: 10) end)

      assert log =~ "StoreEvent dead"
      assert log =~ event.id
      assert log =~ "datomic_unavailable"
      refute log =~ "15000"
      refute log =~ "test-internal-token"
      refute log =~ "sha256"
    end

    test "a stored event logs nothing" do
      event = create_event!()
      stub_answer(201, stored())

      log = capture_log(fn -> run(event) end)

      refute log =~ event.id
    end
  end

  describe "the worker itself" do
    test "is enqueued with the inbox id by the inbox, on the ingestion queue" do
      event = create_event!()

      assert_enqueued(worker: StoreEvent, queue: :ingestion, args: %{inbox_id: event.id})
    end

    test "gives a job up to 10 attempts and 30 seconds per attempt" do
      job = StoreEvent.new(%{inbox_id: Ecto.UUID.generate()})

      assert job.changes.max_attempts == 10
      assert StoreEvent.timeout(%Oban.Job{}) == 30_000
    end

    test "a job in the queue runs and stores the event (the queue and the worker are wired)" do
      event = create_event!()
      stub_answer(201, stored())

      assert %{success: 1, failure: 0, cancelled: 0} = Oban.drain_queue(queue: :ingestion)

      assert reload(event).status == :stored
    end

    test "a job that fails goes back to the queue with the error recorded" do
      event = create_event!()
      stub_answer(503, error_answer("datomic_unavailable", "down"))

      assert %{success: 0, failure: 1} = Oban.drain_queue(queue: :ingestion)

      assert %{status: :received, attempts: 1} = reload(event)

      assert [%{state: "retryable"}] = Repo.all(Oban.Job)
    end
  end
end
