defmodule TrackerWeb.Plugs.RequireWithinRateLimit do
  @moduledoc """
  Holds back a service that calls faster than its bucket allows (see `Tracker.RateLimit`).
  It runs after the API key is checked, so the bucket is the key's `source`, and before the
  body is read, so a refused request costs almost nothing.

  Every answer carries `X-RateLimit-Limit` (the burst) and `X-RateLimit-Remaining`. A
  refused request is a `429` with `Retry-After` in seconds; nothing was recorded, so it is
  safe to send it again.
  """
  import Plug.Conn

  alias Tracker.Metrics
  alias Tracker.RateLimit
  alias TrackerWeb.ApiError

  def init(class) when class in [:write, :read], do: class

  def call(%{assigns: %{source: source}} = conn, class) do
    case RateLimit.check(class, source) do
      :disabled ->
        conn

      {:ok, %{limit: limit, remaining: remaining}} ->
        put_rate_limit_headers(conn, limit, remaining)

      {:error, {:rate_limited, %{limit: limit, retry_after_seconds: seconds}}} ->
        Metrics.record_rate_limited(class)

        conn
        |> put_rate_limit_headers(limit, 0)
        |> put_resp_header("retry-after", Integer.to_string(seconds))
        |> ApiError.send_error(
          429,
          "rate_limited",
          "too many requests, retry later",
          %{retry_after_seconds: seconds}
        )
    end
  end

  defp put_rate_limit_headers(conn, limit, remaining) do
    conn
    |> put_resp_header("x-ratelimit-limit", Integer.to_string(limit))
    |> put_resp_header("x-ratelimit-remaining", Integer.to_string(remaining))
  end
end
