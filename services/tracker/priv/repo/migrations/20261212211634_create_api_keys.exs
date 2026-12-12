defmodule Tracker.Repo.Migrations.CreateApiKeys do
  use Ecto.Migration

  def change do
    create table(:api_keys, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("generate_ulid()")
      add :source, :string, null: false
      add :key_hash, :binary, null: false
      add :key_prefix, :string, null: false
      add :revoked_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    # Authentication looks a key up by its hash, so this is the hot index.
    create unique_index(:api_keys, [:key_hash])
    create index(:api_keys, [:source])

    create constraint(:api_keys, :key_hash_is_sha256, check: "octet_length(key_hash) = 32")
    create constraint(:api_keys, :source_format, check: "source ~ '^[a-z0-9._-]{1,64}$'")
  end
end
