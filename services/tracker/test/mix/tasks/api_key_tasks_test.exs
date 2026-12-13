defmodule Mix.Tasks.Tracker.ApiKeyTasksTest do
  # The tasks print through Mix.shell, which is global, so these tests cannot run in parallel.
  use Tracker.DataCase, async: false

  alias Mix.Tasks.Tracker.{GenApiKey, RevokeApiKey}
  alias Tracker.Accounts

  setup do
    previous = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(previous) end)
    :ok
  end

  defp printed_output do
    receive do
      {:mix_shell, :info, [text]} -> text
    after
      0 -> flunk("the task printed nothing")
    end
  end

  describe "tracker.gen_api_key" do
    test "prints the key and the id" do
      GenApiKey.run(["payment-service"])
      text = printed_output()

      assert [_, key] = Regex.run(~r/key: (etk_\S+)/, text)
      assert [_, id] = Regex.run(~r/id:  (\S+)/, text)
      assert text =~ ~s(source "payment-service")
      assert text =~ "only time the key is shown"
      assert text =~ "mix tracker.revoke_api_key #{id}"

      assert {:ok, %{source: "payment-service", id: ^id}} = Accounts.authenticate_api_key(key)
    end

    test "the printed key is not stored" do
      GenApiKey.run(["payment-service"])
      [_, key] = Regex.run(~r/key: (etk_\S+)/, printed_output())

      %{rows: [[row]]} = Repo.query!("SELECT to_jsonb(api_keys)::text FROM api_keys")
      refute row =~ key
    end

    test "each run creates a new, different key" do
      GenApiKey.run(["payment-service"])
      [_, first] = Regex.run(~r/key: (etk_\S+)/, printed_output())
      GenApiKey.run(["payment-service"])
      [_, second] = Regex.run(~r/key: (etk_\S+)/, printed_output())

      refute first == second
    end

    test "a source with the wrong shape fails and creates nothing" do
      assert_raise Mix.Error, ~r/could not create the key: source/, fn ->
        GenApiKey.run(["Payment Service"])
      end

      assert Repo.aggregate(Tracker.Accounts.ApiKey, :count) == 0
    end

    test "needs exactly one argument" do
      for args <- [[], ["a", "b"]] do
        assert_raise Mix.Error, ~r/usage: mix tracker.gen_api_key <source>/, fn ->
          GenApiKey.run(args)
        end
      end
    end
  end

  describe "tracker.revoke_api_key" do
    test "revokes the key, which then stops authenticating" do
      {:ok, api_key, key} = Accounts.create_api_key("payment-service")
      assert {:ok, _} = Accounts.authenticate_api_key(key)

      RevokeApiKey.run([api_key.id])

      assert printed_output() =~ ~s(Key #{api_key.id} of "payment-service" revoked)
      assert Accounts.authenticate_api_key(key) == :error
    end

    test "revoking twice is harmless" do
      {:ok, api_key, _key} = Accounts.create_api_key("payment-service")

      RevokeApiKey.run([api_key.id])
      RevokeApiKey.run([api_key.id])

      assert Repo.aggregate(Tracker.Accounts.ApiKey, :count) == 1
    end

    test "an unknown id fails" do
      assert_raise Mix.Error, ~r/no API key with id/, fn ->
        RevokeApiKey.run([Ecto.UUID.generate()])
      end

      assert_raise Mix.Error, ~r/no API key with id/, fn -> RevokeApiKey.run(["nope"]) end
    end

    test "needs exactly one argument" do
      assert_raise Mix.Error, ~r/usage: mix tracker.revoke_api_key <id>/, fn ->
        RevokeApiKey.run([])
      end
    end
  end
end
