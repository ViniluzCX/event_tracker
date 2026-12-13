defmodule Tracker.Accounts.ApiKey.Create do
  @moduledoc false
  alias Tracker.Accounts.ApiKey
  alias Tracker.Repo

  @prefix_length 8

  def call(source) when is_binary(source) do
    key = generate_plain_api_key()

    attrs = %{
      source: source,
      key_hash: ApiKey.sha256_of_key(key),
      key_prefix: String.slice(key, 0, @prefix_length)
    }

    case attrs |> ApiKey.changeset() |> Repo.insert() do
      {:ok, api_key} ->
        {:ok, api_key, key}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  defp generate_plain_api_key do
    "etk_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  end
end
