defmodule TrackerWeb.ErrorJSON do
  @moduledoc """
  Errors raised while handling a request, in the API's error shape:
  `{"error": {"code": ..., "message": ..., "details": {}}}`.

  Messages are fixed text: nothing from the exception or the request is repeated.
  """

  def render(template, assigns) do
    status = status_from_template(template)
    {code, message} = describe_error(status, Map.get(assigns, :reason))

    %{error: %{code: code, message: message, details: %{}}}
  end

  defp status_from_template(template) do
    case Integer.parse(template) do
      {status, ".json"} ->
        status

      _other ->
        500
    end
  end

  defp describe_error(400, %Plug.Parsers.ParseError{}),
    do: {"invalid_json", "the request body is not valid JSON"}

  defp describe_error(400, _reason), do: {"bad_request", "the request could not be understood"}
  defp describe_error(404, _reason), do: {"not_found", "route not found"}
  defp describe_error(406, _reason), do: {"not_acceptable", "only application/json is available"}

  defp describe_error(413, _reason),
    do: {"payload_too_large", "the request body is larger than the 64 KB limit"}

  defp describe_error(415, _reason),
    do: {"unsupported_media_type", "the request body must be application/json"}

  defp describe_error(503, _reason),
    do: {"service_unavailable", "the database is unavailable, try again later"}

  defp describe_error(_status, _reason), do: {"internal_error", "unexpected error"}
end
