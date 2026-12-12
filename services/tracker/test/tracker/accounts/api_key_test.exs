defmodule Tracker.Accounts.ApiKeyTest do
  use Tracker.DataCase, async: true

  alias Tracker.Accounts.ApiKey

  defp digest(secret), do: :crypto.hash(:sha256, secret)

  defp attrs(overrides \\ %{}) do
    Map.merge(
      %{source: "payment-service", key_hash: digest("secret-1"), key_prefix: "etk_AbCd"},
      overrides
    )
  end

  defp insert!(overrides \\ %{}),
    do: overrides |> attrs() |> ApiKey.changeset() |> Repo.insert!()

  describe "a new key" do
    test "starts active" do
      key = insert!()

      assert key.revoked_at == nil
      assert key.inserted_at
    end

    test "cannot be created already revoked" do
      assert insert!(%{revoked_at: ~U[2026-12-12 10:00:00Z]}).revoked_at == nil
    end

    test "requires source, hash and prefix" do
      errors = errors_on(ApiKey.changeset(%{}))

      for field <- ~w(source key_hash key_prefix)a do
        assert errors[field] == ["can't be blank"]
      end
    end

    test "the hash is a SHA-256 digest: exactly 32 bytes" do
      for bad <- [<<>>, :binary.copy(<<1>>, 31), :binary.copy(<<1>>, 33), "secret-in-plain-text"] do
        changeset = ApiKey.changeset(attrs(%{key_hash: bad}))

        refute changeset.valid?, inspect(bad)
      end
    end

    test "the source must have the shape the event-store accepts" do
      for bad <- ["Payment Service", "", String.duplicate("a", 65), "svc\n", "a/b"] do
        assert %{source: [_]} = errors_on(ApiKey.changeset(attrs(%{source: bad})))
      end
    end
  end

  describe "uniqueness" do
    test "the same hash cannot be stored twice, even for another source" do
      insert!()

      assert {:error, changeset} =
               %{source: "other-service"} |> attrs() |> ApiKey.changeset() |> Repo.insert()

      assert %{key_hash: ["has already been taken"]} = errors_on(changeset)
    end

    test "a source may have several keys, so keys can be rotated without downtime" do
      insert!(%{key_hash: digest("old")})

      assert {:ok, _} =
               %{key_hash: digest("new"), key_prefix: "etk_NeWk"}
               |> attrs()
               |> ApiKey.changeset()
               |> Repo.insert()

      assert Repo.aggregate(ApiKey, :count) == 2
    end
  end

  describe "database constraints" do
    test "a hash that is not 32 bytes is refused even without the changeset" do
      assert_raise Postgrex.Error, ~r/key_hash_is_sha256/, fn ->
        Repo.query!(
          "INSERT INTO api_keys (source, key_hash, key_prefix, inserted_at, updated_at) VALUES ('svc', $1, 'p', now(), now())",
          ["too-short"]
        )
      end
    end

    test "a source with the wrong shape is refused even without the changeset" do
      assert_raise Postgrex.Error, ~r/source_format/, fn ->
        Repo.query!(
          "INSERT INTO api_keys (source, key_hash, key_prefix, inserted_at, updated_at) VALUES ('Bad Source', $1, 'p', now(), now())",
          [digest("x")]
        )
      end
    end
  end

  describe "secrecy" do
    test "the hash does not appear when the struct is inspected or logged" do
      key = insert!()

      refute inspect(key) =~ Base.encode16(key.key_hash, case: :lower)
      refute inspect(key) =~ inspect(key.key_hash)
      refute inspect(key) =~ "key_hash"
    end
  end

  describe "lookup" do
    test "by hash finds exactly one key, through the unique index" do
      insert!(%{key_hash: digest("a")})
      wanted = insert!(%{key_hash: digest("b")})

      assert Repo.get_by(ApiKey, key_hash: digest("b")).id == wanted.id
      assert Repo.get_by(ApiKey, key_hash: digest("nope")) == nil
    end

    test "both indexes exist" do
      %{rows: rows} =
        Repo.query!("SELECT indexname FROM pg_indexes WHERE tablename = 'api_keys' ORDER BY 1")

      names = List.flatten(rows)

      assert "api_keys_key_hash_index" in names
      assert "api_keys_source_index" in names
    end
  end
end
