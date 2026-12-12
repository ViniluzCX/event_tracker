defmodule Tracker.Inbox.EntryTest do
  use Tracker.DataCase, async: true

  alias Tracker.Inbox.Entry

  @hash "sha256:" <> String.duplicate("a", 64)

  defp attrs(overrides \\ %{}) do
    Map.merge(
      %{
        source: "payment-service",
        event_id: "01J9Z3K8M2Q4R6T8V0WXYZ1234",
        payload: %{"event" => "payment.completed"},
        payload_hash: @hash,
        received_at: ~U[2026-12-12 10:30:02.456Z]
      },
      overrides
    )
  end

  defp insert!(overrides \\ %{}),
    do: overrides |> attrs() |> Entry.changeset() |> Repo.insert!()

  # Runs raw SQL so the CHECK constraints are tested without the changeset in the way.
  defp sql!(statement, params \\ []), do: Repo.query!(statement, params)

  describe "a new entry" do
    test "starts received, with no attempts and nothing stored" do
      entry = insert!()

      assert entry.status == :received
      assert entry.attempts == 0
      assert entry.stored_at == nil
      assert entry.last_error == nil
      assert entry.inserted_at
    end

    test "keeps the payload and received_at exactly" do
      entry = Repo.reload!(insert!(%{payload: %{"a" => [1, 2.5, nil, "é"]}}))

      assert entry.payload == %{"a" => [1, 2.5, nil, "é"]}
      # the database returns microsecond precision; it is the same instant
      assert DateTime.compare(entry.received_at, ~U[2026-12-12 10:30:02.456Z]) == :eq

      assert Tracker.Ingestion.EventParams.format_instant(entry.received_at) ==
               "2026-12-12T10:30:02.456Z"
    end

    test "cannot be created in another state" do
      entry = insert!(%{status: :stored, attempts: 9, stored_at: ~U[2026-12-12 10:30:07Z]})

      assert entry.status == :received
      assert entry.attempts == 0
      assert entry.stored_at == nil
    end

    test "requires every field" do
      changeset = Entry.changeset(%{})

      for field <- ~w(source event_id payload payload_hash received_at)a do
        assert %{^field => ["can't be blank"]} = errors_on(changeset)
      end
    end
  end

  describe "uniqueness of (source, event_id)" do
    test "a second insert of the same event is refused" do
      insert!()

      assert {:error, changeset} = attrs() |> Entry.changeset() |> Repo.insert()
      assert %{source: ["has already been taken"]} = errors_on(changeset)
    end

    test "the same event id from another source is a different event" do
      insert!()

      assert {:ok, _} =
               %{source: "user-service"} |> attrs() |> Entry.changeset() |> Repo.insert()
    end

    test "another event id from the same source is a different event" do
      insert!()

      assert {:ok, _} =
               %{event_id: "01J9Z3K8M2Q4R6T8V0WXYZ9999"}
               |> attrs()
               |> Entry.changeset()
               |> Repo.insert()
    end

    test "ON CONFLICT DO NOTHING inserts nothing and returns no id (how the inbox will use it)" do
      insert!()

      entry =
        attrs()
        |> Entry.changeset()
        |> Repo.insert!(on_conflict: :nothing, conflict_target: [:source, :event_id])

      assert entry.id == nil
      assert Repo.aggregate(Entry, :count) == 1
    end
  end

  describe "status is a native Postgres enum" do
    test "the column has the enum type, not text" do
      %{rows: [[type]]} =
        sql!("""
        SELECT udt_name FROM information_schema.columns
        WHERE table_name = 'events_inbox' AND column_name = 'status'
        """)

      assert type == "events_inbox_status"
    end

    test "its labels are exactly the statuses the schema knows, in lifecycle order" do
      %{rows: [[labels]]} = sql!("SELECT enum_range(NULL::events_inbox_status)::text[]")

      assert labels == Enum.map(Entry.statuses(), &Atom.to_string/1)
    end

    test "the default is received" do
      %{rows: [[default]]} =
        sql!("""
        SELECT column_default FROM information_schema.columns
        WHERE table_name = 'events_inbox' AND column_name = 'status'
        """)

      assert default =~ "'received'::events_inbox_status"
    end

    test "every status survives a round trip through Ecto" do
      for status <- Entry.statuses() do
        entry =
          insert!(%{
            event_id:
              "01J9Z3K8M2Q4R6T8V0WXYZ#{status |> Atom.to_string() |> String.slice(0, 4) |> String.upcase()}"
          })

        stored_at = if status == :stored, do: DateTime.utc_now(), else: nil

        Entry
        |> Repo.get!(entry.id)
        |> Ecto.Changeset.change(status: status, stored_at: stored_at)
        |> Repo.update!()

        assert Repo.get!(Entry, entry.id).status == status
      end
    end

    test "the enum rejects what is not a status, whatever the casing or spacing" do
      for bad <- ["Received", "RECEIVED", " received", "received ", "done", ""] do
        assert_raise Postgrex.Error, ~r/invalid input value for enum/, fn ->
          sql!("UPDATE events_inbox SET status = $1", [bad])
        end
      end
    end

    test "a status is not a text: comparing with an unknown label fails loudly" do
      insert!()

      assert_raise Postgrex.Error, ~r/invalid input value for enum/, fn ->
        sql!("SELECT * FROM events_inbox WHERE status = 'typo'")
      end
    end
  end

  describe "database constraints (they hold even if application code is wrong)" do
    setup do
      %{entry: insert!()}
    end

    test "status must be a known one" do
      assert_raise Postgrex.Error, ~r/invalid input value for enum events_inbox_status/, fn ->
        sql!("UPDATE events_inbox SET status = 'bogus'")
      end
    end

    test "every known status is accepted", %{entry: entry} do
      for status <- ["failed", "dead", "received"] do
        sql!("UPDATE events_inbox SET status = $1 WHERE id = $2", [status, entry.id])
      end

      sql!("UPDATE events_inbox SET status = 'stored', stored_at = now() WHERE id = $1", [
        entry.id
      ])
    end

    test "attempts cannot be negative" do
      assert_raise Postgrex.Error, ~r/attempts_not_negative/, fn ->
        sql!("UPDATE events_inbox SET attempts = -1")
      end
    end

    test "a stored entry must say when it was stored" do
      assert_raise Postgrex.Error, ~r/stored_at_matches_status/, fn ->
        sql!("UPDATE events_inbox SET status = 'stored'")
      end
    end

    test "an entry that is not stored must not have a stored_at" do
      assert_raise Postgrex.Error, ~r/stored_at_matches_status/, fn ->
        sql!("UPDATE events_inbox SET stored_at = now()")
      end
    end

    test "payload_hash must look like sha256:<64 hex>" do
      for bad <- [
            "abc",
            "sha256:" <> String.duplicate("A", 64),
            "sha256:" <> String.duplicate("a", 63)
          ] do
        assert_raise Postgrex.Error, ~r/payload_hash_format/, fn ->
          sql!("UPDATE events_inbox SET payload_hash = $1", [bad])
        end
      end
    end

    test "source must have the shape the event-store accepts" do
      for bad <- ["Payment Service", "", String.duplicate("a", 65), "svc\n"] do
        assert_raise Postgrex.Error, ~r/source_format/, fn ->
          sql!("UPDATE events_inbox SET source = $1", [bad])
        end
      end
    end

    test "a payload and a received_at are mandatory" do
      assert_raise Postgrex.Error, ~r/not_null_violation|null value/, fn ->
        sql!("UPDATE events_inbox SET payload = NULL")
      end

      assert_raise Postgrex.Error, ~r/not_null_violation|null value/, fn ->
        sql!("UPDATE events_inbox SET received_at = NULL")
      end
    end
  end

  describe "indexes" do
    defp index_definition(name) do
      %{rows: [[definition]]} =
        sql!("SELECT indexdef FROM pg_indexes WHERE indexname = $1", [name])

      definition
    end

    test "the unique index covers (source, event_id)" do
      definition = index_definition("events_inbox_source_event_id_index")

      assert definition =~ "UNIQUE"
      assert definition =~ "(source, event_id)"
    end

    test "the pending index is partial, on received_at, only for received rows" do
      definition = index_definition("events_inbox_pending_index")

      assert definition =~ "(received_at)"
      assert definition =~ "received"
      assert definition =~ "WHERE"
    end

    test "the reconciler's query is served by the partial index once the table is large" do
      sql!("""
      INSERT INTO events_inbox
        (source, event_id, payload, payload_hash, received_at, status, stored_at, inserted_at, updated_at)
      SELECT 'svc', 'id-' || n, '{}', 'sha256:' || repeat('a', 64),
             now() - (n || ' seconds')::interval,
             (CASE WHEN n % 100 = 0 THEN 'received' ELSE 'stored' END)::events_inbox_status,
             CASE WHEN n % 100 = 0 THEN NULL ELSE now() END,
             now(), now()
      FROM generate_series(1, 5000) AS n
      """)

      sql!("ANALYZE events_inbox")

      %{rows: plan} =
        sql!("""
        EXPLAIN SELECT id FROM events_inbox
        WHERE status = 'received' AND received_at < now()
        ORDER BY received_at LIMIT 10
        """)

      assert plan |> List.flatten() |> Enum.join("\n") =~ "events_inbox_pending_index"
    end
  end
end
