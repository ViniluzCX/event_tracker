defmodule Mix.Tasks.Tracker.RevokeApiKey do
  @shortdoc "Revokes an API key by id"

  @moduledoc """
  Revokes an API key. It stops authenticating at once. Revoking twice is harmless.

      mix tracker.revoke_api_key <id>
  """
  use Mix.Task

  @impl Mix.Task
  def run([id]) do
    Tracker.MixTasks.start_app_without_job_queues()

    case Tracker.Accounts.revoke_api_key(id) do
      {:ok, api_key} ->
        Mix.shell().info(
          ~s(Key #{api_key.id} of "#{api_key.source}" revoked at #{api_key.revoked_at}.)
        )

      {:error, :not_found} ->
        Mix.raise("no API key with id #{inspect(id)}")
    end
  end

  def run(_args), do: Mix.raise("usage: mix tracker.revoke_api_key <id>")
end
