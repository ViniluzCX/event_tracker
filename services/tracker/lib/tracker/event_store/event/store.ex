defmodule Tracker.EventStore.Event.Store do
  @moduledoc false

  alias Tracker.EventStore.Request

  # An internal-token problem (401, 403) is configuration that a redeploy can fix, and
  # 408 and 429 ask for another attempt: all of them are retried, not given up on.
  @retried_client_errors [401, 403, 408, 429]

  def call(%{"source" => source, "id" => id} = body, opts) do
    case Req.put(Request.build(opts), url: Request.event_path(source, id), json: body) do
      {:ok, %Req.Response{status: status, body: response_body}} ->
        interpret_response(status, response_body)

      {:error, exception} ->
        {:error, {:retry, Request.error_from_exception(exception)}}
    end
  end

  # --- reading the answer -------------------------------------------------------

  defp interpret_response(201, body), do: stored(:created, body)
  defp interpret_response(200, body), do: stored(:already_stored, body)

  defp interpret_response(status, body)
       when status in @retried_client_errors or status >= 500 or status < 400,
       do: {:error, {:retry, Request.error_from_response(status, body)}}

  # Any other 4xx (409: the key holds another payload; 422: the body breaks the contract):
  # the event-store understood the request and refused it, so asking again cannot help.
  defp interpret_response(status, body),
    do: {:error, {:permanent, Request.error_from_response(status, body)}}

  defp stored(outcome, %{"event" => %{"stored_at" => stored_at}}) when is_binary(stored_at) do
    case DateTime.from_iso8601(stored_at) do
      {:ok, datetime, _offset} ->
        {:ok, %{outcome: outcome, stored_at: datetime}}

      {:error, _reason} ->
        unreadable_success()
    end
  end

  defp stored(_outcome, _body), do: unreadable_success()

  # The event-store said "stored" but not in a way we can read. Storing is idempotent,
  # so asking again is safe.
  defp unreadable_success do
    error = %{
      "code" => "unexpected_response",
      "message" => "the event-store answered with a success that could not be read"
    }

    {:error, {:retry, error}}
  end
end
