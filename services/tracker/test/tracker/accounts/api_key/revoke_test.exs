defmodule Tracker.Accounts.ApiKey.RevokeTest do
  use Tracker.DataCase, async: true

  alias Tracker.Accounts

  defp create_key!(source \\ "payment-service") do
    {:ok, api_key, key} = Accounts.create_api_key(source)
    {api_key, key}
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
end
