defmodule Tracker.Accounts.ApiKey.GetTest do
  use Tracker.DataCase, async: true

  alias Tracker.Accounts

  defp create_key!(source \\ "payment-service") do
    {:ok, api_key, key} = Accounts.create_api_key(source)
    {api_key, key}
  end

  describe "get_api_key/1" do
    test "returns the key with that id" do
      {api_key, _key} = create_key!("payment-service")

      assert {:ok, found} = Accounts.get_api_key(api_key.id)
      assert found.id == api_key.id
      assert found.source == "payment-service"
      assert found.revoked_at == nil
    end

    test "returns a revoked key too: getting is not authenticating" do
      {api_key, key} = create_key!()
      {:ok, _} = Accounts.revoke_api_key(api_key.id)

      assert {:ok, found} = Accounts.get_api_key(api_key.id)
      assert %DateTime{} = found.revoked_at
      assert Accounts.authenticate_api_key(key) == :error
    end

    test "tells keys apart by id" do
      {first, _} = create_key!("payment-service")
      {second, _} = create_key!("user-service")

      assert {:ok, %{source: "payment-service"}} = Accounts.get_api_key(first.id)
      assert {:ok, %{source: "user-service"}} = Accounts.get_api_key(second.id)
    end

    test "an id that does not exist is not found" do
      assert Accounts.get_api_key(Ecto.UUID.generate()) == {:error, :not_found}
    end

    test "something that is not an id is not found, and does not raise" do
      for bad <- ["", "nope", "123", nil, 5, :id, ["x"], %{}, "etk_" <> String.duplicate("a", 43)] do
        assert Accounts.get_api_key(bad) == {:error, :not_found}, inspect(bad)
      end
    end

    test "does not hand out the key's hash when printed" do
      {api_key, key} = create_key!()
      {:ok, found} = Accounts.get_api_key(api_key.id)

      refute inspect(found) =~ "key_hash"
      refute inspect(found) =~ key
    end
  end
end
