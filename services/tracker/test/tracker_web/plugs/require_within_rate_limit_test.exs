defmodule TrackerWeb.Plugs.RequireWithinRateLimitTest do
  # The limiter's configuration is global, so this runs alone.
  use TrackerWeb.ConnCase, async: false

  import Tracker.MetricsHelper

  alias Tracker.Accounts
  alias Tracker.Inbox.Event
  alias Tracker.RateLimit
  alias Tracker.Repo

  @moduletag :capture_log

  # 1 request per second and a bucket of 3: the fourth request in a row is refused.
  @limits [enabled: true, write: [per_second: 1, burst: 3], read: [per_second: 1, burst: 3]]

  setup do
    previous = Application.get_env(:tracker, RateLimit)
    Application.put_env(:tracker, RateLimit, @limits)
    on_exit(fn -> Application.put_env(:tracker, RateLimit, previous) end)

    source = "rl-" <> Integer.to_string(System.unique_integer([:positive]))
    {:ok, _api_key, key} = Accounts.create_api_key(source)
    %{source: source, key: key}
  end

  defp authorize(conn, key), do: put_req_header(conn, "authorization", "Bearer " <> key)

  defp post_event(conn, key, n) do
    body = %{
      "event" => "payment.completed",
      "entity" => %{"type" => "payment", "id" => "p#{n}"},
      "timestamp" => "2026-12-12T10:30:00Z"
    }

    conn
    |> authorize(key)
    |> put_req_header("content-type", "application/json")
    |> post(~p"/api/v1/events", Jason.encode!(body))
  end

  defp get_events(conn, key), do: conn |> authorize(key) |> get(~p"/api/v1/events")

  defp stub_event_store do
    test_pid = self()

    Req.Test.stub(Tracker.EventStore, fn conn ->
      send(test_pid, :event_store_called)
      Req.Test.json(conn, %{"items" => [], "next_cursor" => nil})
    end)
  end

  describe "writes (POST /events)" do
    test "the burst is accepted, then 429 with the standard error and a Retry-After", %{
      conn: conn,
      key: key
    } do
      for n <- 1..3, do: assert(post_event(conn, key, n).status == 202)

      refused = post_event(conn, key, 4)

      assert %{
               "error" => %{
                 "code" => "rate_limited",
                 "message" => message,
                 "details" => %{"retry_after_seconds" => 1}
               }
             } =
               json_response(refused, 429)

      assert is_binary(message)
      assert get_resp_header(refused, "retry-after") == ["1"]
    end

    test "every answer says the burst and what is left", %{conn: conn, key: key} do
      assert get_resp_header(post_event(conn, key, 1), "x-ratelimit-limit") == ["3"]
      assert get_resp_header(post_event(conn, key, 1), "x-ratelimit-remaining") == ["1"]
      assert get_resp_header(post_event(conn, key, 2), "x-ratelimit-remaining") == ["0"]

      refused = post_event(conn, key, 3)
      assert get_resp_header(refused, "x-ratelimit-limit") == ["3"]
      assert get_resp_header(refused, "x-ratelimit-remaining") == ["0"]
    end

    test "a refused request records nothing", %{conn: conn, key: key} do
      for n <- 1..3, do: post_event(conn, key, n)
      stored_before = Repo.aggregate(Event, :count)

      assert post_event(conn, key, 4).status == 429
      assert post_event(conn, key, 5).status == 429

      assert Repo.aggregate(Event, :count) == stored_before
    end

    test "requests that end in an error still use up the bucket", %{conn: conn, key: key} do
      bad = fn ->
        conn
        |> authorize(key)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/v1/events", ~s({"event": "x"}))
      end

      assert bad.().status == 422
      assert bad.().status == 422
      assert bad.().status == 422
      assert bad.().status == 429
    end
  end

  describe "the limit comes before the body is read" do
    test "a refused request is a 429 even if its body is not valid JSON", %{conn: conn, key: key} do
      for n <- 1..3, do: post_event(conn, key, n)

      refused =
        conn
        |> authorize(key)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/v1/events", "{not json")

      assert refused.status == 429
    end

    test "nor does the size of the body matter: it is not read", %{conn: conn, key: key} do
      for n <- 1..3, do: post_event(conn, key, n)
      huge = Jason.encode!(%{"event" => "a.b", "pad" => String.duplicate("x", 70_000)})

      refused =
        conn
        |> authorize(key)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/v1/events", huge)

      assert refused.status == 429
    end

    test "while within the limit, the same bad body is still refused as before", %{
      conn: conn,
      key: key
    } do
      malformed = fn ->
        conn
        |> authorize(key)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/v1/events", "{not json")
      end

      assert_error_sent 400, malformed
    end
  end

  describe "reads" do
    test "have their own bucket: GET /events is refused after its burst", %{conn: conn, key: key} do
      stub_event_store()

      for _ <- 1..3, do: assert(get_events(conn, key).status == 200)

      refused = get_events(conn, key)
      assert %{"error" => %{"code" => "rate_limited"}} = json_response(refused, 429)
      assert get_resp_header(refused, "retry-after") == ["1"]
    end

    test "a refused read does not reach the event-store", %{conn: conn, key: key} do
      stub_event_store()
      for _ <- 1..3, do: get_events(conn, key)
      for _ <- 1..3, do: assert_received(:event_store_called)

      get_events(conn, key)

      refute_received :event_store_called
    end

    test "the single event, the timeline and the state share the read bucket", %{
      conn: conn,
      key: key
    } do
      stub_event_store()

      get_events(conn, key)
      conn |> authorize(key) |> get(~p"/api/v1/entities/payment/p1/timeline")
      conn |> authorize(key) |> get(~p"/api/v1/entities/payment/p1/state")

      assert conn |> authorize(key) |> get(~p"/api/v1/events/01ABC") |> Map.fetch!(:status) == 429
    end

    test "using up the writes does not use up the reads, nor the reverse", %{conn: conn, key: key} do
      stub_event_store()
      for n <- 1..3, do: post_event(conn, key, n)
      assert post_event(conn, key, 4).status == 429

      assert get_events(conn, key).status == 200

      for _ <- 1..2, do: get_events(conn, key)
      assert get_events(conn, key).status == 429
      assert post_event(conn, key, 5).status == 429
    end
  end

  describe "who is limited" do
    test "each source has its own bucket", %{conn: conn, key: key} do
      {:ok, _other, other_key} =
        Accounts.create_api_key(
          "rl-other-" <> Integer.to_string(System.unique_integer([:positive]))
        )

      for n <- 1..3, do: post_event(conn, key, n)

      assert post_event(conn, key, 4).status == 429
      assert post_event(conn, other_key, 1).status == 202
    end

    test "two keys of the same source share one bucket", %{conn: conn, source: source, key: key} do
      {:ok, _second, second_key} = Accounts.create_api_key(source)
      post_event(conn, key, 1)
      post_event(conn, second_key, 2)
      post_event(conn, key, 3)

      assert post_event(conn, second_key, 4).status == 429
    end

    test "a request without a valid key is a 401 and never touches a bucket", %{
      conn: conn,
      source: source
    } do
      unkeyed = put_req_header(conn, "content-type", "application/json")
      for _ <- 1..10, do: assert(post(unkeyed, ~p"/api/v1/events", "{}").status == 401)
      for _ <- 1..10, do: assert(get(conn, ~p"/api/v1/events").status == 401)

      assert :ets.lookup(RateLimit.table(), {:write, source}) == []
    end

    test "the health check is never limited", %{conn: conn} do
      for _ <- 1..10, do: assert(get(conn, ~p"/api/v1/health").status == 200)
    end
  end

  describe "the metric" do
    test "counts each refusal by class, and nothing for the requests that were let in", %{
      conn: conn,
      key: key
    } do
      stub_event_store()
      write_before = value("tracker_rate_limit_rejected_total", %{class: "write"})
      read_before = value("tracker_rate_limit_rejected_total", %{class: "read"})

      for n <- 1..3, do: post_event(conn, key, n)
      assert value("tracker_rate_limit_rejected_total", %{class: "write"}) == write_before

      post_event(conn, key, 4)
      post_event(conn, key, 5)
      assert value("tracker_rate_limit_rejected_total", %{class: "write"}) == write_before + 2

      for _ <- 1..4, do: get_events(conn, key)
      assert value("tracker_rate_limit_rejected_total", %{class: "read"}) == read_before + 1
    end

    test "carries no source: a label per service would grow with the number of services", %{
      conn: conn,
      key: key,
      source: source
    } do
      for n <- 1..4, do: post_event(conn, key, n)

      refute Tracker.Metrics.scrape() =~ source
    end
  end

  test "switched off, nothing is limited and no limit headers are sent", %{conn: conn, key: key} do
    Application.put_env(:tracker, RateLimit, Keyword.put(@limits, :enabled, false))

    answers = for n <- 1..6, do: post_event(conn, key, n)

    assert Enum.all?(answers, &(&1.status == 202))
    assert get_resp_header(hd(answers), "x-ratelimit-limit") == []
  end
end
