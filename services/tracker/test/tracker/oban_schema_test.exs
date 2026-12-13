defmodule Tracker.ObanSchemaTest do
  use Tracker.DataCase, async: true

  test "Oban's jobs table exists with the columns the inbox flow relies on" do
    %{rows: rows} =
      Repo.query!("""
      SELECT column_name FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'oban_jobs'
      """)

    columns = rows |> List.flatten() |> MapSet.new()

    assert MapSet.subset?(
             MapSet.new(~w(id state queue worker args attempt max_attempts inserted_at)),
             columns
           )
  end

  test "the migration is at the pinned Oban version" do
    assert Oban.Migration.migrated_version(repo: Repo) == 14
  end
end
