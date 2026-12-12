defmodule Tracker.Accounts do
  @moduledoc """
  API keys: create, authenticate and revoke.

  A key is `etk_` plus 32 random bytes in base64url (47 characters). Only its SHA-256
  is stored, so the key is shown once, when it is created, and never again.
  """
  import Ecto.Query

  alias Tracker.Accounts.ApiKey
  alias Tracker.Repo

  @key_format ~r/\Aetk_[A-Za-z0-9_-]{43}\z/
  @prefix_length 8

  @doc """
  Creates a key for `source`. Returns `{:ok, api_key, key}`, where `key` is the plain
  text for the client. It is not stored and cannot be recovered.
  """
  @spec create_api_key(String.t()) ::
          {:ok, ApiKey.t(), String.t()} | {:error, Ecto.Changeset.t()}
  def create_api_key(source) when is_binary(source) do
    key = generate_plain_api_key()

    attrs = %{
      source: source,
      key_hash: sha256_of_api_key(key),
      key_prefix: String.slice(key, 0, @prefix_length)
    }

    case attrs |> ApiKey.changeset() |> Repo.insert() do
      {:ok, api_key} -> {:ok, api_key, key}
      {:error, changeset} -> {:error, changeset}
    end
  end

  @doc """
  The active key that `key` belongs to, or `:error`.

  Unknown, revoked and malformed keys all give the same `:error`, so a caller cannot
  tell them apart. The lookup is by the hash of the whole key, never by its prefix.
  """
  @spec authenticate_api_key(term()) :: {:ok, ApiKey.t()} | :error
  def authenticate_api_key(key) when is_binary(key) do
    # Anything that cannot be one of our keys is turned away before it is hashed or
    # reaches the database, however large it is.
    with true <- Regex.match?(@key_format, key),
         %ApiKey{} = api_key <- find_active_api_key_by_hash(sha256_of_api_key(key)) do
      {:ok, api_key}
    else
      _ -> :error
    end
  end

  def authenticate_api_key(_other), do: :error

  @doc """
  Revokes a key by id. Revoking a key that is already revoked keeps its original
  `revoked_at`. Returns `{:error, :not_found}` for an unknown id.
  """
  @spec revoke_api_key(String.t()) :: {:ok, ApiKey.t()} | {:error, :not_found}
  def revoke_api_key(id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         %ApiKey{} <- Repo.get(ApiKey, uuid) do
      now = DateTime.utc_now()

      # Conditional, so two concurrent revocations cannot overwrite the first timestamp.
      from(k in ApiKey, where: k.id == ^uuid and is_nil(k.revoked_at))
      |> Repo.update_all(set: [revoked_at: now, updated_at: now])

      {:ok, Repo.get!(ApiKey, uuid)}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "The SHA-256 digest that is stored in place of the key."
  @spec sha256_of_api_key(String.t()) :: binary()
  def sha256_of_api_key(key), do: :crypto.hash(:sha256, key)

  defp generate_plain_api_key do
    "etk_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  end

  defp find_active_api_key_by_hash(hash) do
    Repo.one(from k in ApiKey, where: k.key_hash == ^hash and is_nil(k.revoked_at))
  end
end
