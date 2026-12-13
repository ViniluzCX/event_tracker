defmodule TrackerWeb.TimelineJSON do
  @moduledoc false

  def show(%{page: page}), do: TrackerWeb.EventJSON.index(%{page: page})
end
