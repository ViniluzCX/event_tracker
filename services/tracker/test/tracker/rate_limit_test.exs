defmodule Tracker.RateLimitTest do
  # The configuration is global and the sweep looks at the whole table, so this runs alone.
  use ExUnit.Case, async: false

  alias Tracker.RateLimit

  # 5 requests per second means one every 200 ms; a bucket holds 10.
  @second 1_000_000
  @interval 200_000

  setup do
    previous = Application.get_env(:tracker, RateLimit)

    Application.put_env(:tracker, RateLimit,
      enabled: true,
      write: [per_second: 5, burst: 10],
      read: [per_second: 2, burst: 4]
    )

    on_exit(fn -> Application.put_env(:tracker, RateLimit, previous) end)

    %{source: "svc-" <> Integer.to_string(System.unique_integer([:positive]))}
  end

  defp take(class, source, now), do: RateLimit.check(class, source, now: now)

  defp take_many(class, source, now, count) do
    for _ <- 1..count, do: take(class, source, now)
  end

  defp allowed?({:ok, _}), do: true
  defp allowed?({:error, {:rate_limited, _}}), do: false

  test "a burst is allowed at once, and the next request is not", %{source: source} do
    results = take_many(:write, source, 0, 11)

    assert Enum.count(results, &allowed?/1) == 10
    assert allowed?(List.last(results)) == false
  end

  test "says how many more would be allowed right now", %{source: source} do
    assert {:ok, %{limit: 10, remaining: 9}} = take(:write, source, 0)
    assert {:ok, %{limit: 10, remaining: 8}} = take(:write, source, 0)

    take_many(:write, source, 0, 7)

    assert {:ok, %{remaining: 0}} = take(:write, source, 0)
  end

  test "refills at the configured rate: one request per interval", %{source: source} do
    take_many(:write, source, 0, 10)
    refute allowed?(take(:write, source, 0))

    refute allowed?(take(:write, source, @interval - 1))
    assert allowed?(take(:write, source, @interval))
    refute allowed?(take(:write, source, @interval))

    # Two intervals later, two more.
    assert allowed?(take(:write, source, 3 * @interval))
    assert allowed?(take(:write, source, 3 * @interval))
    refute allowed?(take(:write, source, 3 * @interval))
  end

  test "an idle bucket never holds more than the burst", %{source: source} do
    take(:write, source, 0)

    results = take_many(:write, source, 3_600 * @second, 15)

    assert Enum.count(results, &allowed?/1) == 10
  end

  test "a refused request takes nothing: hammering does not push the wait back", %{source: source} do
    take_many(:write, source, 0, 10)

    for _ <- 1..500, do: take(:write, source, 0)

    assert allowed?(take(:write, source, @interval))
  end

  test "retry_after_seconds is the wait, in whole seconds, never less than 1", %{source: source} do
    take_many(:write, source, 0, 10)

    # One request is due in 200 ms: it is reported as 1 second, not 0.
    assert {:error, {:rate_limited, %{limit: 10, retry_after_seconds: 1}}} =
             take(:write, source, 0)
  end

  test "retry_after_seconds rounds up, and waiting that long really lets the request in" do
    # 1 request per second, a bucket of 3: after the burst, the next is due in a full second.
    Application.put_env(:tracker, RateLimit,
      enabled: true,
      write: [per_second: 1, burst: 3],
      read: [per_second: 1, burst: 1]
    )

    source = "slow-" <> Integer.to_string(System.unique_integer([:positive]))

    take_many(:write, source, 0, 3)

    assert {:error, {:rate_limited, %{retry_after_seconds: 1}}} = take(:write, source, 0)
    assert {:error, {:rate_limited, %{retry_after_seconds: 1}}} = take(:write, source, 500_000)
    assert allowed?(take(:write, source, 1 * @second))

    assert {:error, {:rate_limited, %{retry_after_seconds: 1}}} =
             take(:write, source, 1 * @second)
  end

  test "when the limit is lowered under a bucket that owes, the wait is rounded up", %{
    source: source
  } do
    take_many(:write, source, 0, 10)
    # The bucket now owes 2 s. With a burst of 2 the debt is no longer tolerated: the wait is
    # 1.8 s, which is told as 2, not 1.
    Application.put_env(:tracker, RateLimit,
      enabled: true,
      write: [per_second: 5, burst: 2],
      read: [per_second: 2, burst: 4]
    )

    assert {:error, {:rate_limited, %{retry_after_seconds: 2}}} = take(:write, source, 0)
  end

  test "write and read are separate buckets, with their own sizes", %{source: source} do
    take_many(:write, source, 0, 10)

    assert {:ok, %{limit: 4}} = take(:read, source, 0)
    assert Enum.count(take_many(:read, source, 0, 5), &allowed?/1) == 3
    refute allowed?(take(:write, source, 0))
  end

  test "each source has its own bucket", %{source: source} do
    other = source <> "-other"
    take_many(:write, source, 0, 10)

    refute allowed?(take(:write, source, 0))
    assert allowed?(take(:write, other, 0))
  end

  test "switched off, nothing is limited and nothing is stored", %{source: source} do
    Application.put_env(:tracker, RateLimit,
      enabled: false,
      write: [per_second: 1, burst: 1],
      read: [per_second: 1, burst: 1]
    )

    assert :disabled = take(:write, source, 0)
    assert :disabled = take(:write, source, 0)
    assert :ets.lookup(RateLimit.table(), {:write, source}) == []
  end

  test "only the two classes are accepted", %{source: source} do
    assert_raise FunctionClauseError, fn -> apply(RateLimit, :check, [:delete, source, []]) end
  end

  describe "under concurrency" do
    test "1000 simultaneous requests for one bucket let in exactly the burst", %{source: source} do
      results =
        1..1_000
        |> Task.async_stream(fn _ -> take(:write, source, 0) end,
          max_concurrency: 200,
          ordered: false
        )
        |> Enum.map(fn {:ok, result} -> result end)

      assert Enum.count(results, &allowed?/1) == 10
      assert Enum.count(results, &(not allowed?(&1))) == 990
    end

    test "the remaining counts are all different: no two requests got the same slot", %{
      source: source
    } do
      remaining =
        1..10
        |> Task.async_stream(fn _ -> take(:write, source, 0) end, max_concurrency: 10)
        |> Enum.map(fn {:ok, {:ok, %{remaining: n}}} -> n end)

      assert Enum.sort(remaining) == Enum.to_list(0..9)
    end

    test "different sources do not interfere" do
      sources = for n <- 1..20, do: "par-#{System.unique_integer([:positive])}-#{n}"

      results =
        for source <- sources, _ <- 1..15 do
          {source, Task.async(fn -> take(:write, source, 0) end)}
        end
        |> Enum.map(fn {source, task} -> {source, Task.await(task)} end)

      for source <- sources do
        mine = for {^source, result} <- results, do: result
        assert Enum.count(mine, &allowed?/1) == 10
      end
    end
  end

  describe "sweeping" do
    test "removes the buckets that are full again, and keeps the ones that owe something", %{
      source: source
    } do
      idle = source <> "-idle"
      busy = source <> "-busy"
      take(:write, idle, 0)
      take_many(:write, busy, 0, 10)

      # 300 ms later the idle bucket (one request, 200 ms) is full again; the busy one is not.
      RateLimit.delete_full_buckets(now: 300_000)

      assert :ets.lookup(RateLimit.table(), {:write, idle}) == []
      assert [{_, _}] = :ets.lookup(RateLimit.table(), {:write, busy})
    end

    test "a bucket that was swept starts fresh", %{source: source} do
      take_many(:write, source, 0, 10)
      RateLimit.delete_full_buckets(now: 10 * @second)

      assert {:ok, %{remaining: 9}} = take(:write, source, 10 * @second)
    end

    test "returns how many it removed", %{source: source} do
      take(:write, source <> "-a", 0)
      take(:write, source <> "-b", 0)

      assert RateLimit.delete_full_buckets(now: 10 * @second) >= 2
    end
  end
end
