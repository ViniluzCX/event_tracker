defmodule Tracker.Repo.Migrations.AddObanJobs do
  use Ecto.Migration

  # Oban's own tables. The version is pinned so this migration always builds the
  # same schema; later Oban upgrades get a new migration.
  def up, do: Oban.Migrations.up(version: 14)

  # Version 1 drops everything Oban created.
  def down, do: Oban.Migrations.down(version: 1)
end
