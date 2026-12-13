defmodule Tracker.Inbox.Event.Get do
  @moduledoc false
  alias Tracker.Inbox.Event
  alias Tracker.Repo

  def call(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} ->
        fetch_by_id(uuid)

      :error ->
        {:error, :not_found}
    end
  end

  defp fetch_by_id(uuid) do
    case Repo.get(Event, uuid) do
      %Event{} = event ->
        {:ok, event}

      nil ->
        {:error, :not_found}
    end
  end
end
