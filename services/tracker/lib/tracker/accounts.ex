defmodule Tracker.Accounts do
  @moduledoc """
  API keys. This is the only entry point: callers use these functions and never the
  modules under `Tracker.Accounts.ApiKey`.

  A key is `etk_` plus 32 random bytes in base64url (47 characters). Only its SHA-256
  is stored, so the key is shown once, when it is created, and never again.
  """
  alias Tracker.Accounts.ApiKey

  @doc """
  Creates a key for `source`. Returns `{:ok, api_key, key}`, where `key` is the plain
  text for the client. It is not stored and cannot be recovered.
  """
  @spec create_api_key(String.t()) ::
          {:ok, ApiKey.t(), String.t()} | {:error, Ecto.Changeset.t()}
  defdelegate create_api_key(source), to: ApiKey.Create, as: :call

  @doc """
  The active key that `key` belongs to, or `:error`.

  Unknown, revoked and malformed keys all give the same `:error`, so a caller cannot
  tell them apart. The lookup is by the hash of the whole key, never by its prefix.
  """
  @spec authenticate_api_key(term()) :: {:ok, ApiKey.t()} | :error
  defdelegate authenticate_api_key(key), to: ApiKey.Authenticate, as: :call

  @doc "The key with this id, revoked or not, or `{:error, :not_found}` (also for a malformed id)."
  @spec get_api_key(term()) :: {:ok, ApiKey.t()} | {:error, :not_found}
  defdelegate get_api_key(id), to: ApiKey.Get, as: :call

  @doc """
  Revokes a key by id. Revoking a key that is already revoked keeps its original
  `revoked_at`. Returns `{:error, :not_found}` for an unknown id.
  """
  @spec revoke_api_key(String.t()) :: {:ok, ApiKey.t()} | {:error, :not_found}
  defdelegate revoke_api_key(id), to: ApiKey.Revoke, as: :call
end
