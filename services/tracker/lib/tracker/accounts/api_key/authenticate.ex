defmodule Tracker.Accounts.ApiKey.Authenticate do
  @moduledoc false
  import Ecto.Query

  alias Tracker.Accounts.ApiKey
  alias Tracker.Repo

  @key_format ~r/\Aetk_[A-Za-z0-9_-]{43}\z/

  def call(key) when is_binary(key) do
    # Anything that cannot be one of our keys is turned away before it is hashed or
    # reaches the database, however large it is.
    with true <- Regex.match?(@key_format, key),
         %ApiKey{} = api_key <- find_active_api_key_by_hash(ApiKey.sha256_of_key(key)) do
      {:ok, api_key}
    else
      _ -> :error
    end
  end

  def call(_other), do: :error

  defp find_active_api_key_by_hash(hash) do
    Repo.one(from k in ApiKey, where: k.key_hash == ^hash and is_nil(k.revoked_at))
  end
end
