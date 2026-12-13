defmodule Tracker.Workers.StoreEvent do
  @moduledoc """
  Delivers an inbox event to the event-store and records the outcome.

    * stored (or already stored there): the inbox event becomes `:stored`;
    * refused for good (409, 422...): `:failed`, and the job is cancelled;
    * could not be delivered right now: it stays `:received` and Oban tries again later;
      when the attempts run out it becomes `:dead`.

  Only the inbox id travels in the job. Running it again is always safe: the event-store
  stores idempotently and the inbox only moves an event out of `:received` once.
  """
  use Oban.Worker, queue: :ingestion, max_attempts: 10

  import Ecto.Query, only: [from: 2]

  require Logger

  # While a job is in one of these states, the event is being taken care of.
  @active_job_states [:available, :scheduled, :executing, :retryable]

  alias Tracker.EventStore
  alias Tracker.Inbox
  alias Tracker.Inbox.Event
  alias Tracker.Ingestion.EventParams
  alias Tracker.Metrics

  @doc "The states in which a job for an event counts as waiting or running."
  @spec active_job_states() :: [atom()]
  def active_job_states, do: @active_job_states

  @doc "The jobs that are waiting or running to deliver the inbox event `inbox_id`."
  @spec active_jobs_query(String.t()) :: Ecto.Query.t()
  def active_jobs_query(inbox_id) do
    states = Enum.map(@active_job_states, &Atom.to_string/1)

    from(j in Oban.Job,
      where: j.worker == ^Oban.Worker.to_string(__MODULE__),
      where: j.state in ^states,
      where: fragment("? @> jsonb_build_object('inbox_id', ?::text)", j.args, ^inbox_id)
    )
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"inbox_id" => inbox_id}} = job) do
    case Inbox.get_event(inbox_id) do
      {:ok, %Event{status: :received} = event} ->
        deliver(event, job)

      # Stored by an earlier run that finished, or by another worker: nothing to do.
      {:ok, %Event{status: :stored}} ->
        :ok

      {:ok, %Event{status: status}} ->
        {:cancel, "the event is already #{status}"}

      {:error, :not_found} ->
        {:cancel, "the inbox event does not exist"}
    end
  end

  # An event-store call has its own timeouts; this one only guards against a job that hangs.
  @impl Oban.Worker
  def timeout(_job), do: :timer.seconds(30)

  defp deliver(%Event{} = event, %Oban.Job{} = job) do
    # The log lines of this delivery carry the id the event-store logs too.
    Logger.metadata(request_id: request_id(event, job), inbox_id: event.id)

    body =
      EventParams.build_event_store_put_body(event.payload, event.payload_hash, event.received_at)

    case EventStore.store_event(body, request_id: request_id(event, job)) do
      {:ok, %{stored_at: stored_at}} ->
        record_stored(event, job, stored_at)

      {:error, {:permanent, error}} ->
        record_failed(event, job, error)

      {:error, {:retry, error}} ->
        retry_or_give_up(event, job, error)
    end
  end

  # The same id on both sides, so one request can be followed from the tracker into the
  # event-store logs. Its characters are the ones the event-store accepts.
  defp request_id(%Event{id: id}, %Oban.Job{attempt: attempt}),
    do: "inbox-#{id}-attempt-#{attempt}"

  defp record_stored(event, job, stored_at) do
    attrs = %{status: :stored, attempts: job.attempt, stored_at: stored_at, last_error: nil}
    finish(event, attrs, :ok)
  end

  defp record_failed(event, job, error) do
    log_outcome("failed", event, job, error)
    attrs = %{status: :failed, attempts: job.attempt, last_error: with_timestamp(error)}
    finish(event, attrs, {:cancel, "the event-store refused it: #{error["code"]}"})
  end

  defp retry_or_give_up(event, %Oban.Job{attempt: attempt, max_attempts: max} = job, error)
       when attempt >= max do
    log_outcome("dead", event, job, error)
    attrs = %{status: :dead, attempts: attempt, last_error: with_timestamp(error)}
    finish(event, attrs, {:cancel, "gave up after #{attempt} attempts: #{error["code"]}"})
  end

  defp retry_or_give_up(event, job, error) do
    log_outcome("will retry", event, job, error)
    attrs = %{status: :received, attempts: job.attempt, last_error: with_timestamp(error)}
    finish(event, attrs, {:error, "#{error["code"]}: #{error["message"]}"})
  end

  # Writes the outcome. If the event is no longer :received, someone else finished it first
  # (another worker, or a run whose answer we lost): their result stands and this job is done.
  defp finish(event, attrs, result) do
    case Inbox.update_event_delivery(event.id, attrs) do
      {:ok, _event} ->
        record_metrics(event, attrs)
        result

      {:error, :not_pending} ->
        :ok
    end
  end

  # Counted only when the outcome was written, so a run that lost the race counts nothing.
  defp record_metrics(event, %{status: :stored, stored_at: stored_at}) do
    Metrics.record_delivery_result(:stored)
    Metrics.record_delivery_lag(DateTime.diff(stored_at, event.received_at, :millisecond) / 1000)
  end

  defp record_metrics(_event, %{status: :received}), do: Metrics.record_delivery_result(:retry)
  defp record_metrics(_event, %{status: status}), do: Metrics.record_delivery_result(status)

  defp with_timestamp(error), do: Map.put(error, "at", DateTime.to_iso8601(DateTime.utc_now()))

  # No payload and no token: only ids, the attempt and the error code.
  defp log_outcome(outcome, event, job, error) do
    Logger.warning(
      "StoreEvent #{outcome}: inbox event #{event.id}, attempt #{job.attempt}/#{job.max_attempts}, " <>
        "#{error["code"]} (#{error["status"] || "no status"})"
    )
  end
end
