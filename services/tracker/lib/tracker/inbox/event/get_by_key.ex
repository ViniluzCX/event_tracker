defmodule Tracker.Inbox.Event.GetByKey do
  @moduledoc false
  import Ecto.Query

  alias Tracker.Inbox.Event
  alias Tracker.Repo

  def call(source, event_id) do
    case Repo.one(from e in Event, where: e.source == ^source and e.event_id == ^event_id) do
      %Event{} = event ->
        {:ok, event}

      nil ->
        {:error, :not_found}
    end
  end
end
