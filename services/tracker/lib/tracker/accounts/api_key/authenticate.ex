defmodule Tracker.Accounts.ApiKey.Authenticate do
  @moduledoc false
  import Ecto.Query

  alias Tracker.Accounts.ApiKey
  alias Tracker.Repo

  @key_format ~r/\Aetk_[A-Za-z0-9_-]{43}\z/

  def call(key) when is_binary(key) do
    # Anything that cannot be one of our keys is turned away before it is hashed or
    # reaches the database, however large it is.
    case Regex.match?(@key_format, key) do
      true ->
        find_active_api_key(key)

      false ->
        :error
    end
  end

  def call(_other), do: :error

  defp find_active_api_key(key) do
    hash = ApiKey.sha256_of_key(key)

    case Repo.one(from k in ApiKey, where: k.key_hash == ^hash and is_nil(k.revoked_at)) do
      %ApiKey{} = api_key ->
        {:ok, api_key}

      nil ->
        :error
    end
  end
end
