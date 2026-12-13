defmodule Tracker.EventStore.Entity.GetState do
  @moduledoc false

  alias Tracker.EventStore.Request

  @query_keys ~w(source at known_at)

  def call(type, id, params, opts) do
    path =
      "/internal/v1/entities/#{Request.encode_path_segment(type)}/" <>
        "#{Request.encode_path_segment(id)}/state"

    query = params |> Map.take(@query_keys) |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case Req.get(Request.build(opts), url: path, params: query) do
      {:ok, %Req.Response{status: 200, body: %{"state" => state} = body}} when is_map(state) ->
        {:ok, body}

      {:ok, %Req.Response{status: 404}} ->
        {:error, :not_found}

      {:ok, %Req.Response{status: 422, body: %{"error" => %{"code" => "invalid_query"} = error}}} ->
        {:error, {:invalid_query, get_in(error, ["details", "fields"]) || []}}

      {:ok,
       %Req.Response{status: 422, body: %{"error" => %{"code" => "too_many_events"} = error}}} ->
        {:error, {:too_many_events, Map.get(error, "details", %{})}}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:unavailable, Request.error_from_response(status, body)}}

      {:error, exception} ->
        {:error, {:unavailable, Request.error_from_exception(exception)}}
    end
  end
end
