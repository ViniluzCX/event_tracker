defmodule Tracker.Repo.Migrations.CreateGenerateUlid do
  use Ecto.Migration

  def up do
    execute "CREATE EXTENSION IF NOT EXISTS pgcrypto"

    execute """
    CREATE FUNCTION generate_ulid() RETURNS uuid
    LANGUAGE sql
    VOLATILE
    AS $$
      SELECT (
        lpad(to_hex(floor(extract(epoch FROM clock_timestamp()) * 1000)::bigint), 12, '0')
        || encode(gen_random_bytes(10), 'hex')
      )::uuid
    $$
    """
  end

  def down do
    execute "DROP FUNCTION generate_ulid()"
  end
end
