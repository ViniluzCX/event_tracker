defmodule Tracker.LogFormatterTest do
  use ExUnit.Case, async: true

  alias Tracker.LogFormatter

  defp format(msg, meta \\ %{}) do
    event = %{level: :info, msg: msg, meta: Map.put_new(meta, :time, 1_000_000_000_123_456)}
    event |> LogFormatter.format(%{}) |> IO.iodata_to_binary()
  end

  defp decode!(line), do: line |> String.trim_trailing("\n") |> Jason.decode!()

  test "is one line of JSON with time, level, service and message" do
    line = format({:string, "hello"})

    assert String.ends_with?(line, "\n")
    assert length(String.split(line, "\n", trim: true)) == 1

    assert %{"level" => "info", "service" => "tracker", "message" => "hello", "time" => time} =
             decode!(line)

    assert {:ok, _, _} = DateTime.from_iso8601(time)
    assert time == "2001-09-09T01:46:40.123456Z"
  end

  test "carries the request id and the inbox id, as text" do
    decoded = decode!(format({:string, "x"}, %{request_id: "rid-1", inbox_id: "abc"}))

    assert decoded["request_id"] == "rid-1"
    assert decoded["inbox_id"] == "abc"
  end

  test "leaves out the fields that are not set" do
    decoded = decode!(format({:string, "x"}))

    refute Map.has_key?(decoded, "request_id")
    refute Map.has_key?(decoded, "inbox_id")
  end

  test "writes no metadata beyond the ones it names" do
    decoded =
      decode!(format({:string, "x"}, %{token: "secret", payload: %{a: 1}, mfa: {A, :b, 1}}))

    assert Map.keys(decoded) |> Enum.sort() == ["level", "message", "service", "time"]
  end

  test "a newline in the message cannot start a second log line" do
    line = format({:string, "first\n{\"level\":\"error\",\"message\":\"forged\"}"})

    assert length(String.split(line, "\n", trim: true)) == 1
    assert decode!(line)["message"] =~ "forged"
    assert decode!(line)["level"] == "info"
  end

  test "reports and format strings become text" do
    assert decode!(format({:report, %{a: 1}}))["message"] =~ "a: 1"
    assert decode!(format({~c"~s and ~p", ["one", {:a, 1}]}))["message"] == "one and {a,1}"
  end

  test "iodata and unicode messages are written as text" do
    assert decode!(format({:string, ["caf", [233], " ", "😀"]}))["message"] == "café 😀"
  end

  test "a message that is not valid UTF-8 still produces a line" do
    decoded = decode!(format({:string, <<0xFF, 0xFE, "x">>}))

    assert decoded["level"] == "info"
    assert is_binary(decoded["message"])
  end

  test "a broken format string does not crash the logger" do
    assert decode!(format({~c"~d", ["not a number"]}))["message"] =~ "not a number"
  end
end
