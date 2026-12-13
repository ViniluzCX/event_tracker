defmodule TrackerWeb.StateJSON do
  @moduledoc false

  # The event-store's answer as it is, plus whose events it was worked out from.
  def show(%{state: state, source: source}) do
    %{data: Map.put(state, "source", source)}
  end
end
