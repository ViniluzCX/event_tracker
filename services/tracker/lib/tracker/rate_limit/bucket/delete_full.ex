defmodule Tracker.RateLimit.Bucket.DeleteFull do
  @moduledoc false

  # A bucket whose instant is not in the future owes nothing. The condition is checked on
  # each entry as it is deleted, so a bucket a request has just pushed forward is kept.
  def call(now) do
    spec = [{{:_, :"$1"}, [{:"=<", :"$1", now}], [true]}]

    :ets.select_delete(Tracker.RateLimit.table(), spec)
  end
end
