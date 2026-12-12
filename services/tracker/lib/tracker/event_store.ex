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
end
