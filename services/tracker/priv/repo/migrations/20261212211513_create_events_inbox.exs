defmodule Tracker.Repo.Migrations.CreateEventsInbox do
  use Ecto.Migration

  def change do
    create table(:events_inbox, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("generate_ulid()")
      add :source, :string, null: false
      add :event_id, :string, null: false
      add :payload, :map, null: false
      add :payload_hash, :string, null: false
      add :received_at, :utc_datetime_usec, null: false
      add :status, :string, null: false, default: "received"
      add :attempts, :integer, null: false, default: 0
      add :last_error, :map
      add :stored_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:events_inbox, [:source, :event_id])

    create index(:events_inbox, [:received_at],
             where: "status = 'received'",
             name: :events_inbox_pending_index
           )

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
