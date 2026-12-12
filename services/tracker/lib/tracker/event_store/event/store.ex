defmodule Tracker.EventStore.Event.Store do
  @moduledoc false

  @connect_timeout 5_000
  @receive_timeout 10_000
  @max_message_length 200

  # An internal-token problem (401, 403) is configuration that a redeploy can fix, and
  # 408 and 429 ask for another attempt: all of them are retried, not given up on.
  @retried_client_errors [401, 403, 408, 429]

  def call(%{"source" => source, "id" => id} = body, opts) do
    config = Application.fetch_env!(:tracker, :event_store)
    request_id = Keyword.get_lazy(opts, :request_id, &generate_request_id/0)

    case Req.put(build_request(config, request_id), url: event_path(source, id), json: body) do
      {:ok, %Req.Response{status: status, body: response_body}} ->
        interpret_response(status, response_body)

      {:error, exception} ->
        {:error, {:retry, transport_error(exception)}}
    end
  end

  defp build_request(config, request_id) do
    [
      base_url: Keyword.fetch!(config, :url),
      auth: {:bearer, Keyword.fetch!(config, :token)},
      headers: [{"x-request-id", request_id}],
      # Oban owns retrying: a second layer here would only multiply the attempts.
      retry: false,
      max_redirects: 0,
      receive_timeout: @receive_timeout,
      connect_options: [timeout: @connect_timeout]
    ]
    |> Req.new()
    |> Req.merge(Keyword.get(config, :req_options, []))
  end

  defp event_path(source, id) do
    "/internal/v1/events/#{URI.encode(source, &URI.char_unreserved?/1)}/#{URI.encode(id, &URI.char_unreserved?/1)}"
  end

  defp generate_request_id, do: "tracker-" <> Ecto.UUID.generate()

  # --- reading the answer -------------------------------------------------------

  defp interpret_response(201, body), do: stored(:created, body)
  defp interpret_response(200, body), do: stored(:already_stored, body)

  defp interpret_response(status, body)
       when status in @retried_client_errors or status >= 500 or status < 400,
       do: {:error, {:retry, event_store_error(status, body)}}

  # Any other 4xx (409: the key holds another payload; 422: the body breaks the contract):
  # the event-store understood the request and refused it, so asking again cannot help.
  defp interpret_response(status, body),
    do: {:error, {:permanent, event_store_error(status, body)}}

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

  defp event_store_error(status, %{"error" => %{"code" => code, "message" => message}})
       when is_binary(code) and is_binary(message) do
    %{
      "status" => status,
      "code" => code,
      "message" => String.slice(message, 0, @max_message_length)
    }
  end

  defp event_store_error(status, _body) do
    %{
      "status" => status,
      "code" => "unexpected_response",
      "message" => "unexpected response from the event-store"
    }
  end

  defp transport_error(exception) do
    %{
      "code" => "transport_error",
      "message" => exception |> Exception.message() |> String.slice(0, @max_message_length)
    }
  end
end
