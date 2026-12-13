defmodule Mix.Tasks.Tracker.GenApiKey do
  @shortdoc "Creates an API key for a source and prints it once"

  @moduledoc """
  Creates an API key for a source and prints it. The key is shown only this once.

      mix tracker.gen_api_key payment-service
  """
  use Mix.Task

  @impl Mix.Task
  def run([source]) do
    Tracker.MixTasks.start_app_without_job_queues()

    case Tracker.Accounts.create_api_key(source) do
      {:ok, api_key, key} ->
        Mix.shell().info("""

        API key created for source "#{api_key.source}".

          id:  #{api_key.id}
          key: #{key}

        This is the only time the key is shown. Store it now: only its hash is kept.
        Revoke it with: mix tracker.revoke_api_key #{api_key.id}
        """)

      {:error, changeset} ->
        Mix.raise("could not create the key: " <> format_changeset_errors(changeset))
    end
  end

  def run(_args), do: Mix.raise("usage: mix tracker.gen_api_key <source>")

  defp format_changeset_errors(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
    |> Enum.map_join("; ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
  end
end
