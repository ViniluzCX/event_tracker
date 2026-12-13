defmodule Tracker.EventStore.Entity.GetTimeline do
  @moduledoc false

  alias Tracker.EventStore.{Page, Request}

  def call(type, id, params, opts) do
    path =
      "/internal/v1/entities/#{Request.encode_path_segment(type)}/" <>
        "#{Request.encode_path_segment(id)}/events"

    Page.get(path, params, opts)
  end
end
