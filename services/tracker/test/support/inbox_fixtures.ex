defmodule Tracker.InboxFixtures do
  @moduledoc """
  Test helpers for inbox events and their jobs, so a test can set up a situation
  (an old event, a lost job, a job in a given state) in one line.
  """
  import Ecto.Query

  alias Tracker.Inbox
  alias Tracker.Inbox.Event
  alias Tracker.Ingestion.EventParams
  alias Tracker.Repo
  alias Tracker.Workers.StoreEvent

  @doc """
  Creates a `:received` event through the real path (so its job exists too). Without an
  "id" in `overrides` the server generates one, so every call is a new event.
  """
  def create_event!(overrides \\ %{}, received_at \\ DateTime.utc_now()) do
    create_event_from!("payment-service", overrides, received_at)
  end

  @doc "Like `create_event!/2`, for an event sent by the service `source`."
  def create_event_from!(source, overrides \\ %{}, received_at \\ DateTime.utc_now()) do
    body =
      Map.merge(
        %{
          "event" => "payment.completed",
          "entity" => %{"type" => "payment", "id" => "payment-123"},
          "timestamp" => "2026-12-12T10:30:00Z",
          "properties" => %{"amount" => 15_000}
        },
        overrides
      )

    {:ok, parsed} = EventParams.validate_and_normalize(body, source)
    {:created, event} = Inbox.find_or_create_event(parsed, received_at)
    event
  end

  @doc "Moves `received_at` back by `minutes`."
  def make_older!(%Event{id: id}, minutes) do
    Repo.update_all(from(e in Event, where: e.id == ^id),
      set: [received_at: DateTime.add(DateTime.utc_now(), -minutes * 60, :second)]
    )
  end

  @doc "Makes the event `:dead`, as if its attempts had run out."
  def make_dead!(%Event{id: id}) do
    {:ok, event} =
      Inbox.update_event_delivery(id, %{
        status: :dead,
        attempts: 10,
        last_error: %{"code" => "datomic_unavailable", "status" => 503}
      })

    event
  end

  @doc "Makes the event `:failed`, as if the event-store had refused it for good."
  def make_failed!(%Event{id: id}) do
    {:ok, event} =
      Inbox.update_event_delivery(id, %{
        status: :failed,
        attempts: 1,
        last_error: %{"code" => "payload_conflict", "status" => 409, "message" => "refused"}
      })

    event
  end

  @doc "The jobs of the event, whatever their state."
  def jobs_of(%Event{id: id}), do: Repo.all(jobs_query(id))

  @doc "Puts every job of the event in `state` (a string such as \"completed\")."
  def set_job_state!(%Event{id: id}, state) do
    Repo.update_all(jobs_query(id), set: [state: state])
  end

  @doc "Removes every job of the event, as if it had been lost."
  def delete_jobs!(%Event{id: id}), do: Repo.delete_all(jobs_query(id))

  defp jobs_query(id) do
    from(j in Oban.Job,
      where: j.worker == ^Oban.Worker.to_string(StoreEvent),
      where: fragment("? @> jsonb_build_object('inbox_id', ?::text)", j.args, ^id)
    )
  end
end
