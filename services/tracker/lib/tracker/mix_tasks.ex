defmodule Tracker.MixTasks do
  @moduledoc """
  What the Mix tasks share. A task starts the whole application, which would also start
  the job queues: a command-line run would then pick up and deliver events next to the
  server. Tasks start the application without job processing instead.
  """

  @doc "Starts the application with no Oban queues and no Oban plugins."
  @spec start_app_without_job_queues() :: term()
  def start_app_without_job_queues do
    # Only before the application starts: changing the setting afterwards would do nothing.
    case List.keymember?(Application.started_applications(), :tracker, 0) do

      true ->
         :already_started

      false ->
        configure_oban_without_job_processing()
    end

    Mix.Task.run("app.start")
  end

  @doc "The Oban configuration with job processing switched off."
  @spec without_job_processing(keyword()) :: keyword()
  def without_job_processing(oban_config),
    do: Keyword.merge(oban_config, queues: false, plugins: false)

  defp configure_oban_without_job_processing do
    Application.put_env(
      :tracker,
      Oban,
      without_job_processing(Application.fetch_env!(:tracker, Oban))
    )
  end
end
