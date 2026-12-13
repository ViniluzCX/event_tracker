defmodule Tracker.RateLimit.Bucket.Take do
  @moduledoc false
  # Generic cell rate algorithm. A bucket is a single instant, `tat`: when the bucket would
  # be empty of debt if no more requests came. Each request pushes it forward by one
  # `interval` (the time one request takes to refill). A request is allowed while `tat`
  # stays within `burst` intervals of now, which is exactly a bucket of `burst` that
  # refills at one request per interval.

  def call(key, per_second, burst, now) do
    interval = div(1_000_000, per_second)

    attempt(key, interval, interval * burst, burst, now)
  end

  defp attempt(key, interval, window, burst, now) do
    stored = lookup(key)
    new_tat = max(now, stored || now) + interval
    debt = new_tat - now

    if debt > window do
      {:error,
       {:rate_limited, %{limit: burst, retry_after_seconds: seconds_until(debt - window)}}}
    else
      case replace(key, stored, new_tat) do
        true -> {:ok, %{limit: burst, remaining: div(window - debt, interval)}}
        # Another request changed the bucket between the read and the write: look again.
        false -> attempt(key, interval, window, burst, now)
      end
    end
  end

  defp lookup(key) do
    case :ets.lookup(Tracker.RateLimit.table(), key) do
      [{^key, tat}] -> tat
      [] -> nil
    end
  end

  defp replace(key, nil, new_tat), do: :ets.insert_new(Tracker.RateLimit.table(), {key, new_tat})

  # Compare and swap: only replaces the entry if it still holds the value that was read. In
  # a match specification body a tuple is a function call, so the key is marked :const.
  defp replace(key, old_tat, new_tat) do
    spec = [{{key, old_tat}, [], [{{{:const, key}, new_tat}}]}]

    :ets.select_replace(Tracker.RateLimit.table(), spec) == 1
  end

  # Whole seconds, rounded up: a wait of a fraction of a second is 1, never 0, because a
  # Retry-After of 0 invites an instant retry. (microseconds is always above zero here.)
  defp seconds_until(microseconds), do: div(microseconds + 999_999, 1_000_000)
end
