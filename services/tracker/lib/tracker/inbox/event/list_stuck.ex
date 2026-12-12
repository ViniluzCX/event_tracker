defmodule Tracker.Inbox.Event.ListStuck do
  @moduledoc false
  import Ecto.Query

  alias Tracker.Inbox.Event
  alias Tracker.Repo
  alias Tracker.Workers.StoreEvent

  @default_older_than_minutes 5
  @default_limit 500

  def call(opts) do
    older_than_minutes = Keyword.get(opts, :older_than_minutes, @default_older_than_minutes)
    limit = Keyword.get(opts, :limit, @default_limit)
    cutoff = DateTime.add(DateTime.utc_now(), -older_than_minutes * 60, :second)
    states = Enum.map(StoreEvent.active_job_states(), &Atom.to_string/1)

    # A job of this event that is waiting or running, written as a correlated subquery so
    # the database can skip every event that has one.
    active_job =
      from j in Oban.Job,
        where: j.worker == ^Oban.Worker.to_string(StoreEvent),
        where: j.state in ^states,
        where:
          fragment("? @> jsonb_build_object('inbox_id', ?::text)", j.args, parent_as(:event).id)

    Repo.all(
      from e in Event,
        as: :event,
        where: e.status == :received and e.received_at < ^cutoff,
        where: not exists(active_job),
        order_by: [asc: e.received_at],
        limit: ^limit
    )
  end
end
