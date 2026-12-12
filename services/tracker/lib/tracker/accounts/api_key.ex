defmodule Tracker.Accounts.ApiKey do
  @moduledoc """
  An API key. Only its SHA-256 hash is stored, and `source` is the service the key
  speaks for: the source of an event comes from here, never from the request body.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "api_keys" do
    field :source, :string
    # redact: true keeps the hash out of inspect output and logs.
    field :key_hash, :binary, redact: true
    field :key_prefix, :string
    field :revoked_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @doc "Changeset for a new key. It starts active: `revoked_at` is not cast."
  def changeset(api_key \\ %__MODULE__{}, attrs) do
    api_key
    |> cast(attrs, [:source, :key_hash, :key_prefix])
    |> validate_required([:source, :key_hash, :key_prefix])
    |> validate_format(:source, ~r/\A[a-z0-9._-]{1,64}\z/)
    |> validate_change(:key_hash, fn :key_hash, hash ->
      if byte_size(hash) == 32, do: [], else: [key_hash: "must be a SHA-256 digest (32 bytes)"]
    end)
    |> unique_constraint(:key_hash)
  end
end
