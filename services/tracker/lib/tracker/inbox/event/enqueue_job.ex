defmodule Tracker.Inbox.Event.EnqueueJob do
  @moduledoc false
  import Ecto.Query

  alias Tracker.Inbox.Event
  alias Tracker.Repo
  alias Tracker.Workers.StoreEvent

  def call(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} ->
        uuid |> enqueue_in_transaction() |> unwrap()

      :error ->
        {:error, :not_found}
    end
  end

  defp enqueue_in_transaction(uuid) do
    Repo.transaction(fn -> enqueue_while_holding_the_event(uuid) end)
  end

  # The event's row is locked first. Two callers for the same event line up here, and the
  # second one sees the first one's job: that is what keeps it to one active job per event.
  # (Oban's own `unique` option is not used: its lock is skipped in test mode and it only
  # *tries* the lock, so it cannot be the thing the guarantee rests on.)
  defp enqueue_while_holding_the_event(uuid) do
    case Repo.one(from e in Event, where: e.id == ^uuid, lock: "FOR UPDATE") do
      %Event{status: :received} ->
        insert_job_unless_one_is_active(uuid)

      %Event{} ->
        Repo.rollback(:not_pending)

      nil ->
        Repo.rollback(:not_found)
    end
  end

  defp insert_job_unless_one_is_active(uuid) do
    case Repo.exists?(StoreEvent.active_jobs_query(uuid)) do
      true ->
        :already_queued

      false ->
        {:ok, _job} = %{inbox_id: uuid} |> StoreEvent.new() |> Oban.insert()
        :enqueued
    end
  end

  defp unwrap({:ok, outcome}), do: {:ok, outcome}
  defp unwrap({:error, reason}), do: {:error, reason}
end
