defmodule Tracker.MixTasksTest do
  use ExUnit.Case, async: true

  alias Tracker.MixTasks

  @oban_config [
    repo: Tracker.Repo,
    queues: [ingestion: 10],
    plugins: [{Oban.Plugins.Pruner, max_age: 60}]
  ]

  test "switches off the queues and the plugins" do
    config = MixTasks.without_job_processing(@oban_config)

    assert config[:queues] == false
    assert config[:plugins] == false
  end

  test "keeps everything else, such as the repo, so jobs can still be inserted" do
    config = MixTasks.without_job_processing(@oban_config)

    assert config[:repo] == Tracker.Repo
  end

  test "does not touch the running application's configuration" do
    before = Application.fetch_env!(:tracker, Oban)

    MixTasks.start_app_without_job_queues()

    assert Application.fetch_env!(:tracker, Oban) == before
  end

  test "the application's real configuration does run the ingestion queue" do
    # Tests run Oban in manual mode, but the configured queues are what dev and prod use.
    config = Config.Reader.read!("config/config.exs", env: :dev)[:tracker][Oban]

    assert config[:queues] == [ingestion: 10]
  end
end
