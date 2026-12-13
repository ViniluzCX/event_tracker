defmodule Tracker.Repo.Migrations.UseEnumForInboxStatus do
  use Ecto.Migration

  def up do
    execute "CREATE TYPE events_inbox_status AS ENUM ('received', 'stored', 'failed', 'dead')"

    drop constraint(:events_inbox, :status_is_known)
    drop constraint(:events_inbox, :stored_at_matches_status)
    drop index(:events_inbox, [:received_at], name: :events_inbox_pending_index)

    execute "ALTER TABLE events_inbox ALTER COLUMN status DROP DEFAULT"

    execute """
    ALTER TABLE events_inbox
      ALTER COLUMN status TYPE events_inbox_status USING status::text::events_inbox_status
    """

    execute "ALTER TABLE events_inbox ALTER COLUMN status SET DEFAULT 'received'"

    create_stored_at_constraint()
    create_pending_index()
  end

  def down do
    drop constraint(:events_inbox, :stored_at_matches_status)
    drop index(:events_inbox, [:received_at], name: :events_inbox_pending_index)

    execute "ALTER TABLE events_inbox ALTER COLUMN status DROP DEFAULT"

    execute """
    ALTER TABLE events_inbox ALTER COLUMN status TYPE varchar(255) USING status::text
    """

    execute "ALTER TABLE events_inbox ALTER COLUMN status SET DEFAULT 'received'"
    execute "DROP TYPE events_inbox_status"

    create constraint(:events_inbox, :status_is_known,
             check: "status IN ('received', 'stored', 'failed', 'dead')"
           )

    create_stored_at_constraint()
    create_pending_index()
  end

  defp create_stored_at_constraint do
    create constraint(:events_inbox, :stored_at_matches_status,
             check: "(status = 'stored') = (stored_at IS NOT NULL)"
           )
  end

  defp create_pending_index do
    create index(:events_inbox, [:received_at],
             where: "status = 'received'",
             name: :events_inbox_pending_index
           )
  end
end
