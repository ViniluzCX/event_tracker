defmodule Tracker.Events do
  @moduledoc """
  Reading events back, for one service: every function takes the `source` of the API
  key and only ever returns that service's events. This is the only entry point.
  """

  @type unavailable :: {:unavailable, map()}

  @doc """
  One event, wherever it is in its life.

    * `{:ok, %{status: :stored, event: record}}`: it is in the event-store.
    * `{:ok, %{status: status, inbox_event: row}}`: it is not stored yet; `status` is
      `:received` (waiting or being retried), `:failed` (the event-store refused it for
      good) or `:dead` (the retries ran out). `row.last_error` says why, if it does.
    * `{:error, :not_found}`: unknown to both.
    * `{:error, {:unavailable, error}}`: the event-store could not answer, so the event
      is not reported as missing when it may not be.
  """
  @spec get_event(String.t(), String.t()) ::
          {:ok, map()} | {:error, :not_found | unavailable()}
  def get_event(source, id), do: __MODULE__.Event.Get.call(source, id)

  @doc """
  A page of the service's events. `params` may carry `"type"`, `"from"`, `"to"`,
  `"limit"`, `"cursor"` and `"order"`; a `"source"` in it is ignored, the key's source
  always applies.

    * `{:ok, %{"items" => [...], "next_cursor" => cursor_or_nil}}`
    * `{:error, {:invalid_query, fields}}`
    * `{:error, {:unavailable, error}}`
  """
  @spec list_events(String.t(), map()) :: {:ok, map()} | {:error, term()}
  def list_events(source, params), do: __MODULE__.Event.List.call(source, params)

  @doc """
  The service's events of one entity, oldest first by default. Same `params` and results
  as `list_events/2`.
  """
  @spec get_entity_timeline(String.t(), String.t(), String.t(), map()) ::
          {:ok, map()} | {:error, term()}
  def get_entity_timeline(source, type, id, params),
    do: __MODULE__.Entity.GetTimeline.call(source, type, id, params)
end
