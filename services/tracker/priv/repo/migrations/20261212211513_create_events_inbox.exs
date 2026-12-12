defmodule Tracker.Repo.Migrations.CreateEventsInbox do
  use Ecto.Migration

  def change do
    create table(:events_inbox) do
      add :source, :string, null: false
      add :event_id, :string, null: false
      # The normalized event exactly as hashed (see Tracker.Ingestion.EventParams).
      add :payload, :map, null: false
      add :payload_hash, :string, null: false
      # Generated once when the event is accepted and reused on every retry.
      add :received_at, :utc_datetime_usec, null: false
      add :status, :string, null: false, default: "received"
      add :attempts, :integer, null: false, default: 0
      add :last_error, :map
      add :stored_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    # Decides the race between two requests for the same event: one insert wins.
    create unique_index(:events_inbox, [:source, :event_id])

    # What the reconciler scans: events accepted but not yet stored, oldest first.
    # Partial, so it stays small however many events are already stored.
    create index(:events_inbox, [:received_at],
             where: "status = 'received'",
             name: :events_inbox_pending_index
           )

    # Invariants the database enforces even if application code has a bug.
    create constraint(:events_inbox, :status_is_known,
             check: "status IN ('received', 'stored', 'failed', 'dead')"
           )

    create constraint(:events_inbox, :attempts_not_negative, check: "attempts >= 0")

    create constraint(:events_inbox, :stored_at_matches_status,
             check: "(status = 'stored') = (stored_at IS NOT NULL)"
           )

    create constraint(:events_inbox, :payload_hash_format,
             check: "payload_hash ~ '^sha256:[0-9a-f]{64}$'"
           )

    create constraint(:events_inbox, :source_format, check: "source ~ '^[a-z0-9._-]{1,64}$'")
  end
end
