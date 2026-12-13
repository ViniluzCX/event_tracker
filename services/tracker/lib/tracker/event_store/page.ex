defmodule Tracker.EventStore.Page do
  @moduledoc false
  # Reads one page of events from a list endpoint. The event-store owns the validation of
  # the query (limit, order, dates, cursor), so a refusal of it is passed on as it is.

  alias Tracker.EventStore.Request

  @query_keys ~w(type source from to limit cursor order)

  def get(path, params, opts) do
    query = params |> Map.take(@query_keys) |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case Req.get(Request.build(opts), url: path, params: query) do
      {:ok, %Req.Response{status: 200, body: %{"items" => items} = body}} when is_list(items) ->
        {:ok, %{"items" => items, "next_cursor" => body["next_cursor"]}}

      {:ok, %Req.Response{status: 422, body: %{"error" => %{"code" => "invalid_query"} = error}}} ->
        {:error, {:invalid_query, get_in(error, ["details", "fields"]) || []}}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:unavailable, Request.error_from_response(status, body)}}

      {:error, exception} ->
        {:error, {:unavailable, Request.error_from_exception(exception)}}
    end
  end
end
