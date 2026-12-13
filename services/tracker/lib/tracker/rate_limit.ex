defmodule Tracker.RateLimit do
  @moduledoc """
  How fast one service may call the API. Each `source` has two buckets, `:write` (sending
  events) and `:read` (looking them up), so one cannot starve the other.

  A bucket holds up to `burst` requests and refills at `per_second`: a service can send a
  short burst at once, then settles at the steady rate. The state is one number per bucket
  in an ETS table, updated with a compare-and-swap, so a request never waits on a lock or a
  process.

  It lives in the memory of one node. With several nodes each would allow the full rate, and
  a restart empties the buckets. This is the only entry point.
  """

  @table :tracker_rate_limit

  @type class :: :write | :read
  @type info :: %{limit: pos_integer(), remaining: non_neg_integer()}
  @type denied :: %{limit: pos_integer(), retry_after_seconds: pos_integer()}

  @doc false
  def table, do: @table

  @doc """
  Takes one request from the `source`'s bucket of this `class`.

    * `{:ok, %{limit: burst, remaining: n}}`: allowed; `n` more would be allowed right now.
    * `{:error, {:rate_limited, %{limit: burst, retry_after_seconds: s}}}`: not allowed;
      nothing was taken, and trying again after `s` seconds will succeed.
    * `:disabled`: limiting is switched off by configuration.

  Option `:now` (microseconds on the monotonic clock) is for tests.
  """
  @spec check(class(), String.t(), keyword()) ::
          {:ok, info()} | {:error, {:rate_limited, denied()}} | :disabled
  def check(class, source, opts \\ []) when class in [:write, :read] and is_binary(source) do
    config = Application.get_env(:tracker, __MODULE__, [])

    if Keyword.get(config, :enabled, true) do
      rate = Keyword.fetch!(config, class)
      now = Keyword.get_lazy(opts, :now, fn -> System.monotonic_time(:microsecond) end)

      __MODULE__.Bucket.Take.call({class, source}, rate[:per_second], rate[:burst], now)
    else
      :disabled
    end
  end

  @doc """
  Forgets the buckets that are full again, which are the same as a bucket that was never
  used. Returns how many were removed. A service that stops calling leaves no trace.
  """
  @spec delete_full_buckets(keyword()) :: non_neg_integer()
  def delete_full_buckets(opts \\ []) do
    now = Keyword.get_lazy(opts, :now, fn -> System.monotonic_time(:microsecond) end)

    __MODULE__.Bucket.DeleteFull.call(now)
  end
end
