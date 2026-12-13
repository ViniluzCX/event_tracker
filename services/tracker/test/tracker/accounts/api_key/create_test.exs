defmodule Tracker.Accounts.ApiKey.CreateTest do
  use Tracker.DataCase, async: true

  alias Tracker.Accounts
  alias Tracker.Accounts.ApiKey

  defp create_key!(source \\ "payment-service") do
    {:ok, api_key, key} = Accounts.create_api_key(source)
    {api_key, key}
  end

  describe "create_api_key/1" do
    test "returns the key once, in the agreed format" do
      {api_key, key} = create_key!()

      assert key =~ ~r/\Aetk_[A-Za-z0-9_-]{43}\z/
      assert String.length(key) == 47
      assert api_key.source == "payment-service"
      assert api_key.revoked_at == nil
    end

    test "the key is 32 random bytes in base64url, without padding" do
      {_api_key, "etk_" <> secret} = create_key!()

      assert {:ok, bytes} = Base.url_decode64(secret, padding: false)
      assert byte_size(bytes) == 32
      refute secret =~ "="
    end

    test "stores only the SHA-256 of the whole key and its first 8 characters" do
      {api_key, key} = create_key!()
      stored = Repo.get!(ApiKey, api_key.id)

      assert stored.key_hash == :crypto.hash(:sha256, key)
      assert stored.key_prefix == String.slice(key, 0, 8)
      assert stored.key_prefix =~ ~r/\Aetk_/
    end

    test "the plain key is not stored anywhere in the row" do
      {_api_key, key} = create_key!()

      %{rows: [[row]]} = Repo.query!("SELECT to_jsonb(api_keys)::text FROM api_keys")

      refute row =~ key
      refute row =~ String.slice(key, 4, 20)
    end

    test "every key is different" do
      keys = for _ <- 1..200, do: create_key!() |> elem(1)

      assert length(Enum.uniq(keys)) == 200
    end

    test "a source with the wrong shape is refused" do
      assert {:error, changeset} = Accounts.create_api_key("Payment Service")
      assert %{source: [_]} = errors_on(changeset)
      assert Repo.aggregate(ApiKey, :count) == 0
    end

    test "a source can have several keys" do
      {_, first} = create_key!()
      {_, second} = create_key!()

      refute first == second
      assert Repo.aggregate(ApiKey, :count) == 2
    end
  end
end
