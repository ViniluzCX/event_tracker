defmodule Tracker.EventStore.Request do
  @moduledoc false
  # What every call to the event-store has in common: where it is, how to authenticate,
  # how long to wait, and how to turn a failure into the small error map the rest of the
  # tracker uses.

  @connect_timeout 5_000
  @receive_timeout 10_000
  @max_message_length 200

  def build(opts) do
    config = Application.fetch_env!(:tracker, :event_store)
    request_id = Keyword.get_lazy(opts, :request_id, &generate_request_id/0)

    [
      base_url: Keyword.fetch!(config, :url),
      auth: {:bearer, Keyword.fetch!(config, :token)},
      headers: [{"x-request-id", request_id}],
      # Oban owns retrying deliveries, and a reader that waits for a retry makes its own
      # client wait: a second layer here would only multiply the attempts.
      retry: false,
      max_redirects: 0,
      receive_timeout: @receive_timeout,
      connect_options: [timeout: @connect_timeout]
    ]
    |> Req.new()
    |> Req.merge(Keyword.get(config, :req_options, []))
  end

  def encode_path_segment(value), do: URI.encode(value, &URI.char_unreserved?/1)

  def event_path(source, id) do
    "/internal/v1/events/#{encode_path_segment(source)}/#{encode_path_segment(id)}"
  end

  def error_from_response(status, %{"error" => %{"code" => code, "message" => message}})
      when is_binary(code) and is_binary(message) do
    %{
      "status" => status,
      "code" => code,
      "message" => String.slice(message, 0, @max_message_length)
    }
  end

  def error_from_response(status, _body) do
    %{
      "status" => status,
      "code" => "unexpected_response",
      "message" => "unexpected response from the event-store"
    }
  end

  def error_from_exception(exception) do
    %{
      "code" => "transport_error",
      "message" => exception |> Exception.message() |> String.slice(0, @max_message_length)
    }
  end

  defp generate_request_id, do: "tracker-" <> Ecto.UUID.generate()
end
