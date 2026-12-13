defmodule Tracker.EventStore.Event.Get do
  @moduledoc false

  alias Tracker.EventStore.Request

  def call(source, id, opts) do
    case Req.get(Request.build(opts), url: Request.event_path(source, id)) do
      {:ok, %Req.Response{status: 200, body: %{"id" => _} = event}} ->
        {:ok, event}

      {:ok, %Req.Response{status: 404}} ->
        {:error, :not_found}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:unavailable, Request.error_from_response(status, body)}}

      {:error, exception} ->
        {:error, {:unavailable, Request.error_from_exception(exception)}}
    end
  end
end
