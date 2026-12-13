defmodule Tracker.EventStore.Event.List do
  @moduledoc false

  alias Tracker.EventStore.Page

  def call(params, opts), do: Page.get("/internal/v1/events", params, opts)
end
