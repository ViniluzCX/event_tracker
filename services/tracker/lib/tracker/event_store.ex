defmodule Tracker.EventStore do
  @moduledoc """
  The event-store service, reached over its internal HTTP API. This is the only entry
  point: callers use these functions and never the modules under
  `Tracker.EventStore.Event`.
  """

  @type error :: %{required(String.t()) => term()}

  @type result ::
          {:ok, %{outcome: :created | :already_stored, stored_at: DateTime.t()}}
          | {:error, {:permanent | :retry, error()}}

  @doc """
  Stores an event (`PUT /internal/v1/events/{source}/{id}`), idempotently.

  `body` is the event-store body, as built by
  `Tracker.Ingestion.EventParams.build_event_store_put_body/3`. Options: `:request_id`,
  sent as `X-Request-Id` so both services log the same id.

    * `{:ok, %{outcome: :created, stored_at: _}}`: it was stored now.
    * `{:ok, %{outcome: :already_stored, stored_at: _}}`: it was stored before, with the
      same content. Both mean the event is safely in the event-store.
    * `{:error, {:permanent, error}}`: retrying cannot help (the event conflicts with a
      stored one, or does not match the contract).
    * `{:error, {:retry, error}}`: try again later (the event-store failed, could not be
      reached, or refused the internal token, which is a configuration problem that a
      redeploy can fix).

  `error` is a small map with `"status"` (when there was a response), `"code"` and
  `"message"`. Nothing from the response body beyond that is kept.
  """
  @spec store_event(map(), keyword()) :: result()
  def store_event(body, opts \\ []), do: __MODULE__.Event.Store.call(body, opts)

  @type page :: %{required(String.t()) => term()}

  @type read_error ::
          {:unavailable, error()}
          | {:invalid_query, [map()]}

  @doc """
  Reads one stored event (`GET /internal/v1/events/{source}/{id}`).

    * `{:ok, event}`: the event, as the event-store describes it.
    * `{:error, :not_found}`: it is not in the event-store (it may still be waiting in the
      inbox: that is for the caller to find out).
    * `{:error, {:unavailable, error}}`: the event-store could not answer.
  """
  @spec get_event(String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, :not_found | {:unavailable, error()}}
  def get_event(source, id, opts \\ []), do: __MODULE__.Event.Get.call(source, id, opts)

  @doc """
  Reads a page of events (`GET /internal/v1/events`). `params` is a map with any of
  `"type"`, `"source"`, `"from"`, `"to"`, `"limit"`, `"cursor"` and `"order"`; the
  event-store validates them. Returns `{:ok, %{"items" => [...], "next_cursor" => _}}`,
  `{:error, {:invalid_query, fields}}` or `{:error, {:unavailable, error}}`.
  """
  @spec list_events(map(), keyword()) :: {:ok, page()} | {:error, read_error()}
  def list_events(params, opts \\ []), do: __MODULE__.Event.List.call(params, opts)

  @doc """
  Reads the events of one entity (`GET /internal/v1/entities/{type}/{id}/events`), oldest
  first by default. Same `params` and results as `list_events/2`, except `"type"`.
  """
  @spec get_entity_timeline(String.t(), String.t(), map(), keyword()) ::
          {:ok, page()} | {:error, read_error()}
  def get_entity_timeline(type, id, params, opts \\ []),
    do: __MODULE__.Entity.GetTimeline.call(type, id, params, opts)
end
