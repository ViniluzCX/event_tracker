defmodule Tracker.Inbox.Event.RequeueDead do
  @moduledoc false
  import Ecto.Query

  alias Tracker.Inbox
  alias Tracker.Inbox.Event
  alias Tracker.Repo
  alias Tracker.Workers.StoreEvent

  def call(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} ->
        uuid |> revive_in_transaction() |> read_back()

      :error ->
        {:error, :not_found}
    end
  end

  defp revive_in_transaction(uuid) do
    Repo.transaction(fn -> revive_while_holding_the_event(uuid) end)
  end

  # The event's row is locked, so two people reviving the same event line up and the second
  # finds it already received. Status and job change in one transaction: the event is never
  # received without a job.
  defp revive_while_holding_the_event(uuid) do
    case Repo.one(from e in Event, where: e.id == ^uuid, lock: "FOR UPDATE") do
      %Event{status: :dead} ->
        make_received_and_queue_job(uuid)

      %Event{} ->
        Repo.rollback(:not_dead)

      nil ->
        Repo.rollback(:not_found)
    end
  end

  # last_error stays, as a record of why it died, until a delivery succeeds and clears it.
  defp make_received_and_queue_job(uuid) do
    {1, _rows} =
      Repo.update_all(from(e in Event, where: e.id == ^uuid),
        set: [status: :received, attempts: 0, updated_at: DateTime.utc_now()]
      )

    {:ok, _job} = %{inbox_id: uuid} |> StoreEvent.new() |> Oban.insert()
    uuid
  end

  defp read_back({:ok, uuid}), do: Inbox.get_event(uuid)
  defp read_back({:error, reason}), do: {:error, reason}
end
