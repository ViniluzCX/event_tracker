defmodule Tracker.RateLimitConfigTest do
  # Reads runtime.exs under different environment variables, which are global.
  use ExUnit.Case, async: false

  @variables ~w(RATE_LIMIT_ENABLED RATE_LIMIT_WRITE_PER_SECOND RATE_LIMIT_WRITE_BURST
                RATE_LIMIT_READ_PER_SECOND RATE_LIMIT_READ_BURST)

  setup do
    previous = Map.new(@variables, &{&1, System.get_env(&1)})

    on_exit(fn ->
      for {name, value} <- previous do
        if value, do: System.put_env(name, value), else: System.delete_env(name)
      end
    end)

    for name <- @variables, do: System.delete_env(name)
    :ok
  end

  # What the application would be configured with in development, from config.exs and then
  # runtime.exs: the same two files, in the same order.
  defp configured do
    base = Config.Reader.read!("config/config.exs", env: :dev)
    runtime = Config.Reader.read!("config/runtime.exs", env: :dev)

    Config.Reader.merge(base, runtime)[:tracker][Tracker.RateLimit]
  end

  test "without variables: on, 50 per second with a burst of 100 for writes, 10 and 20 for reads" do
    assert configured() == [
             enabled: true,
             write: [per_second: 50, burst: 100],
             read: [per_second: 10, burst: 20]
           ]
  end

  test "each value can be set, and what is not set keeps its default" do
    System.put_env("RATE_LIMIT_WRITE_PER_SECOND", "7")
    System.put_env("RATE_LIMIT_READ_BURST", "3")

    config = configured()

    assert config[:write] |> Enum.sort() == [burst: 100, per_second: 7]
    assert config[:read] |> Enum.sort() == [burst: 3, per_second: 10]
  end

  test "it can be switched off" do
    System.put_env("RATE_LIMIT_ENABLED", "false")

    assert configured()[:enabled] == false
  end

  test "a value that is not a whole number from 1 to 1000000 stops the boot" do
    for bad <- ["0", "-5", "abc", "1.5", "", "1000001", "10 "] do
      System.put_env("RATE_LIMIT_WRITE_BURST", bad)

      assert_raise RuntimeError, ~r/RATE_LIMIT_WRITE_BURST must be a whole number/, fn ->
        configured()
      end
    end
  end

  test "RATE_LIMIT_ENABLED accepts only true or false" do
    for bad <- ["yes", "1", "TRUE", ""] do
      System.put_env("RATE_LIMIT_ENABLED", bad)

      assert_raise RuntimeError, ~r/RATE_LIMIT_ENABLED must be true or false/, fn ->
        configured()
      end
    end
  end

  test "the test environment keeps the limiter off whatever the variables say" do
    System.put_env("RATE_LIMIT_ENABLED", "true")

    base = Config.Reader.read!("config/config.exs", env: :test)
    runtime = Config.Reader.read!("config/runtime.exs", env: :test)

    assert Config.Reader.merge(base, runtime)[:tracker][Tracker.RateLimit][:enabled] == false
  end
end
