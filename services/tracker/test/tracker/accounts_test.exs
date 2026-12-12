defmodule Tracker.AccountsTest do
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

  describe "authenticate/1" do
    test "finds the key and tells whose it is" do
      {api_key, key} = create_key!("payment-service")

      assert {:ok, found} = Accounts.authenticate_api_key(key)
      assert found.id == api_key.id
      assert found.source == "payment-service"
    end

    test "each key belongs to its own source" do
      {_, payments} = create_key!("payment-service")
      {_, users} = create_key!("user-service")

      assert {:ok, %{source: "payment-service"}} = Accounts.authenticate_api_key(payments)
      assert {:ok, %{source: "user-service"}} = Accounts.authenticate_api_key(users)
    end

    test "an unknown key is refused" do
      create_key!()
      unknown = "etk_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

      assert Accounts.authenticate_api_key(unknown) == :error
    end

    test "a key with one character changed is refused" do
      {_, key} = create_key!()
      last = String.last(key)
      swapped = String.slice(key, 0..-2//1) <> if(last == "A", do: "B", else: "A")

      assert Accounts.authenticate_api_key(swapped) == :error
    end

    test "the prefix alone is not enough: the whole key is compared by hash" do
      {api_key, key} = create_key!()
      same_prefix = api_key.key_prefix <> String.duplicate("x", 39)

      assert String.length(same_prefix) == 47
      assert Accounts.authenticate_api_key(same_prefix) == :error
      assert {:ok, _} = Accounts.authenticate_api_key(key)
    end

    test "a revoked key is refused" do
      {api_key, key} = create_key!()
      {:ok, _} = Accounts.revoke_api_key(api_key.id)

      assert Accounts.authenticate_api_key(key) == :error
    end

    test "revoking one key leaves the others working" do
      {old, old_key} = create_key!()
      {_, new_key} = create_key!()
      {:ok, _} = Accounts.revoke_api_key(old.id)

      assert Accounts.authenticate_api_key(old_key) == :error
      assert {:ok, _} = Accounts.authenticate_api_key(new_key)
    end

    test "anything that is not a well-formed key is refused, without an error" do
      {_, key} = create_key!()

      for bad <- [
            nil,
            "",
            "etk_",
            "etk_short",
            "ETK_" <> String.slice(key, 4..-1//1),
            "etk_" <> String.duplicate("A", 42),
            "etk_" <> String.duplicate("A", 44),
            key <> "\n",
            " " <> key,
            key <> " ",
            "etk_" <> String.duplicate("=", 43),
            "etk_" <> String.duplicate("é", 43),
            String.duplicate("a", 1_000_000),
            123,
            :etk,
            [key],
            %{key: key}
          ] do
        assert Accounts.authenticate_api_key(bad) == :error,
               inspect(bad, limit: 5, printable_limit: 40)
      end
    end

    test "malformed input never reaches the database; a well-formed key costs one query" do
      {_, key} = create_key!()
      test_pid = self()

      :telemetry.attach(
        "count-queries-#{inspect(test_pid)}",
        [:tracker, :repo, :query],
        fn _event, _measurements, _metadata, _config ->
          if self() == test_pid, do: send(test_pid, :query)
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach("count-queries-#{inspect(test_pid)}") end)

      for bad <- [nil, "", "etk_short", String.duplicate("a", 1_000_000), key <> "\n", 123] do
        assert Accounts.authenticate_api_key(bad) == :error
      end

      refute_received :query

      assert {:ok, _} = Accounts.authenticate_api_key(key)
      assert_received :query
      refute_received :query
    end

    test "a key that is revoked and one that never existed look the same" do
      {api_key, key} = create_key!()
      {:ok, _} = Accounts.revoke_api_key(api_key.id)
      never = "etk_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

      assert Accounts.authenticate_api_key(key) == Accounts.authenticate_api_key(never)
    end
  end

  describe "revoke_api_key/1" do
    test "marks the key as revoked" do
      {api_key, _key} = create_key!()

      assert {:ok, revoked} = Accounts.revoke_api_key(api_key.id)
      assert %DateTime{} = revoked.revoked_at
    end

    test "revoking again keeps the first timestamp" do
      {api_key, _key} = create_key!()
      {:ok, first} = Accounts.revoke_api_key(api_key.id)
      Process.sleep(3)
      {:ok, second} = Accounts.revoke_api_key(api_key.id)

      assert DateTime.compare(first.revoked_at, second.revoked_at) == :eq
    end

    test "an unknown id is not found" do
      assert Accounts.revoke_api_key(Ecto.UUID.generate()) == {:error, :not_found}
    end

    test "something that is not an id is not found, and does not raise" do
      for bad <- ["", "nope", "123", nil, 5, "etk_x"] do
        assert Accounts.revoke_api_key(bad) == {:error, :not_found}, inspect(bad)
      end
    end
  end

  describe "hash_key/1" do
    test "is the SHA-256 of the key" do
      assert Accounts.sha256_of_api_key("etk_abc") == :crypto.hash(:sha256, "etk_abc")
      assert byte_size(Accounts.sha256_of_api_key("etk_abc")) == 32
    end
  end
end
