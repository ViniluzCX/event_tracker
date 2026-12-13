defmodule Tracker.Repo.Migrations.AddGivenUpIndexToEventsInbox do
  use Ecto.Migration

  # The metrics count failed and dead events every few seconds. They are few, so an index
  # that holds only them keeps that count small however many events are stored. Its
  # condition is the one the query states, which is what lets the database use it.
  def change do
    create index(:events_inbox, [:status],
             where: "status IN ('failed', 'dead')",
             name: :events_inbox_given_up_index
           )
  end
end
