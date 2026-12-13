defmodule Tracker.Ingestion.CanonicalTest do
  use ExUnit.Case, async: true

  alias Tracker.Ingestion.Canonical

  defp decode!(json), do: Jason.decode!(json)
  defp canonical_json_of_text(json), do: json |> decode!() |> Canonical.canonical_json()
  defp hash_of_json_text(json), do: json |> decode!() |> Canonical.sha256_of_canonical_json()

  describe "objects" do
    test "keys are sorted, recursively" do
      assert canonical_json_of_text(~s({"b":1,"a":{"y":1,"x":2}})) ==
               ~s({"a":{"x":2,"y":1},"b":1})
    end

    test "objects inside arrays are sorted too, and array order is kept" do
      assert canonical_json_of_text(~s([{"b":1,"a":2},{"d":3,"c":4}])) ==
               ~s([{"a":2,"b":1},{"c":4,"d":3}])
    end

    test "keys are ordered by bytes, so uppercase sorts before lowercase" do
      assert canonical_json_of_text(~s({"b":1,"B":2,"a":3})) == ~s({"B":2,"a":3,"b":1})
    end

    test "large objects are sorted too (the VM only iterates small maps in key order)" do
      keys = for i <- 1..200, do: "key_#{i}"
      map = Map.new(keys, &{&1, 1})

      written_keys =
        Regex.scan(~r/"(key_\d+)"/, Canonical.canonical_json(map)) |> Enum.map(&List.last/1)

      assert written_keys == Enum.sort(keys)

      nested = Canonical.canonical_json(%{"list" => [map]})

      assert Regex.scan(~r/"(key_\d+)"/, nested) |> Enum.map(&List.last/1) == Enum.sort(keys)
    end

    test "empty containers" do
      assert canonical_json_of_text("{}") == "{}"
      assert canonical_json_of_text("[]") == "[]"
      assert canonical_json_of_text(~s({"a":{},"b":[]})) == ~s({"a":{},"b":[]})
    end
  end

  describe "arrays" do
    test "order is part of the meaning" do
      assert canonical_json_of_text("[2,1,3]") == "[2,1,3]"
      refute hash_of_json_text("[1,2]") == hash_of_json_text("[2,1]")
    end
  end

  describe "numbers" do
    test "integers stay integers, including very large ones" do
      assert canonical_json_of_text("[0,1,-7,100]") == "[0,1,-7,100]"

      assert canonical_json_of_text("123456789012345678901234567890") ==
               "123456789012345678901234567890"
    end

    test "a float with an integral value becomes an integer" do
      assert canonical_json_of_text("[1.0,100.0,1e2,1E2,-3.0,2.50e1]") == "[1,100,100,100,-3,25]"
    end

    test "negative zero is zero" do
      assert canonical_json_of_text("[-0.0,-0,0.0]") == "[0,0,0]"
    end

    test "other floats use the shortest text that reads back identically" do
      assert canonical_json_of_text("[0.10,1.50,0.1e0]") == "[0.1,1.5,0.1]"
      assert canonical_json_of_text("[0.30000000000000004]") == "[0.30000000000000004]"
      assert canonical_json_of_text("[123456789.123]") == "[1.23456789123E8]"
    end

    test "1, 1.0 and 1e0 mean the same value and hash the same" do
      assert hash_of_json_text(~s({"n":1})) == hash_of_json_text(~s({"n":1.0}))
      assert hash_of_json_text(~s({"n":1})) == hash_of_json_text(~s({"n":1e0}))
      assert hash_of_json_text(~s({"n":100})) == hash_of_json_text(~s({"n":1e2}))
    end

    test "integral floats are converted only while doubles are exact (below 2^53)" do
      assert canonical_json_of_text("9007199254740991.0") == "9007199254740991"
      assert canonical_json_of_text("9007199254740992.0") == "9.007199254740992E15"
      assert canonical_json_of_text("1e300") == "1.0E300"
    end

    test "floats are written like Java's Double.toString (the event-store re-serializes them that way)" do
      # Every expected text below was produced by Double.toString on the JVM.
      cases = [
        {"0.1", "0.1"},
        {"0.001", "0.001"},
        {"9.99e-4", "9.99E-4"},
        {"0.000123", "1.23E-4"},
        {"4.5e-5", "4.5E-5"},
        {"123456.789", "123456.789"},
        {"9999999.5", "9999999.5"},
        {"12345678.5", "1.23456785E7"},
        {"123456789012.5", "1.234567890125E11"},
        # integral and below 2^53: an integer, not scientific notation
        {"1.5e15", "1500000000000000"},
        # integral but at least 2^53: stays a float, in Java's style
        {"1.5e16", "1.5E16"},
        {"3.14159265358979", "3.14159265358979"},
        {"0.30000000000000004", "0.30000000000000004"},
        {"-12345678.5", "-1.23456785E7"},
        {"-0.000123", "-1.23E-4"}
      ]

      for {input, expected} <- cases do
        assert canonical_json_of_text(input) == expected, input
      end
    end

    test "tiny and fractional values keep their value" do
      assert canonical_json_of_text("1e-7") == "1.0E-7"
      refute hash_of_json_text("0.1") == hash_of_json_text("0.2")
    end
  end

  describe "other values" do
    test "null is not the same as a missing field" do
      assert canonical_json_of_text(~s({"a":null})) == ~s({"a":null})
      refute hash_of_json_text(~s({"a":null})) == hash_of_json_text("{}")
    end

    test "booleans" do
      assert canonical_json_of_text("[true,false]") == "[true,false]"
      refute hash_of_json_text("true") == hash_of_json_text(~s("true"))
    end

    test "numbers and numeric strings are different" do
      refute hash_of_json_text(~s({"a":1})) == hash_of_json_text(~s({"a":"1"}))
    end
  end

  describe "strings" do
    test "only the required escapes are used" do
      assert canonical_json_of_text(~s(["a\\"b","a\\\\b","line\\nbreak","tab\\t","\\u0001"])) ==
               ~s(["a\\"b","a\\\\b","line\\nbreak","tab\\t","\\u0001"])
    end

    test "other characters are written as they are, not as \\u escapes" do
      assert canonical_json_of_text(~s(["\\u00e9","😀","a/b"])) == ~s(["é","😀","a/b"])
    end

    test "different escapes for the same character give the same text" do
      assert hash_of_json_text(~s({"a":"\\u00e9"})) == hash_of_json_text(~s({"a":"é"}))
      assert hash_of_json_text(~s({"a":"\\/"})) == hash_of_json_text(~s({"a":"/"}))
    end

    test "there is no Unicode normalization (documented limit)" do
      composed = "\u00e9"
      decomposed = "e\u0301"

      refute Canonical.sha256_of_canonical_json(%{"a" => composed}) ==
               Canonical.sha256_of_canonical_json(%{"a" => decomposed})
    end

    test "keys are escaped like values" do
      assert canonical_json_of_text(~s({"a\\"b":1})) == ~s({"a\\"b":1})
    end
  end

  describe "hash" do
    test "has the format the event-store expects" do
      assert Canonical.sha256_of_canonical_json(%{}) =~ ~r/^sha256:[0-9a-f]{64}$/
    end

    test "matches an independently computed SHA-256 (known vectors)" do
      assert Canonical.sha256_of_canonical_json(%{"a" => 1}) ==
               "sha256:015abd7f5cc57a2dd94b7590f04ad8084273905ee33ec5cebeae62276a97f862"

      assert Canonical.sha256_of_canonical_json(%{"b" => [2, 1], "a" => %{"y" => 1, "x" => "é"}}) ==
               "sha256:3c0c4b9f022b27209b132f93e590f360e2366cfc9b9d84baa6b6230ad72ffaef"
    end

    test "any change of value changes the hash" do
      base = ~s({"id":"x","properties":{"amount":15000,"tags":["a","b"]}})

      for changed <- [
            ~s({"id":"y","properties":{"amount":15000,"tags":["a","b"]}}),
            ~s({"id":"x","properties":{"amount":15001,"tags":["a","b"]}}),
            ~s({"id":"x","properties":{"amount":15000,"tags":["b","a"]}}),
            ~s({"id":"x","properties":{"amount":15000,"tags":["a","b"],"extra":1}}),
            ~s({"id":"x","properties":{"amount":15000}})
          ] do
        refute hash_of_json_text(changed) == hash_of_json_text(base), changed
      end
    end

    test "the same event written differently hashes the same" do
      a =
        ~s({"id":"x","entity":{"type":"payment","id":"p1"},"properties":{"amount":15000,"fee":1.50}})

      b = """
      {
        "properties": { "fee": 1.5, "amount": 1.5e4 },
        "entity": { "id": "p1", "type": "payment" },
        "id": "x"
      }
      """

      assert hash_of_json_text(a) == hash_of_json_text(b)
    end
  end

  describe "invalid input" do
    test "non-JSON terms are rejected, never silently stringified" do
      assert_raise ArgumentError, fn -> Canonical.canonical_json(%{a: 1}) end
      assert_raise ArgumentError, fn -> Canonical.canonical_json(%{"a" => :atom}) end
      assert_raise ArgumentError, fn -> Canonical.canonical_json({1, 2}) end
      assert_raise ArgumentError, fn -> Canonical.canonical_json(~D[2026-01-01]) end
    end
  end

  describe "properties over random documents" do
    # A small deterministic generator (fixed seed), so no extra dependency is needed.
    defp random_value(depth) do
      kinds = if depth == 0, do: 6, else: 8

      case :rand.uniform(kinds) do
        1 ->
          nil

        2 ->
          Enum.random([true, false])

        3 ->
          :rand.uniform(2_000_000) - 1_000_000

        4 ->
          Enum.random([0.5, 1.0, 2.25, -3.0, 1.0e-3, 12.5, 100.0, 7.0e10])

        5 ->
          Enum.random(["", "a", "é", "😀", "with \"quotes\"", "line\nbreak", "a/b"])

        6 ->
          Enum.random(["x", "y"])

        7 ->
          for _ <- 1..:rand.uniform(4), do: random_value(depth - 1)

        8 ->
          random_object(depth - 1)
      end
    end

    defp random_object(depth) do
      keys = Enum.take_random(["a", "b", "c", "d", "é", "B", "k1", "k2"], :rand.uniform(5))
      Map.new(keys, fn key -> {key, random_value(depth)} end)
    end

    # JSON text with every object's keys written in a random order.
    defp shuffled_json(map) when is_map(map) do
      members =
        map
        |> Enum.shuffle()
        |> Enum.map(fn {k, v} -> Jason.encode!(k) <> ":" <> shuffled_json(v) end)

      "{" <> Enum.join(members, " , ") <> "}"
    end

    defp shuffled_json(list) when is_list(list),
      do: "[" <> Enum.map_join(list, " , ", &shuffled_json/1) <> "]"

    defp shuffled_json(other), do: Jason.encode!(other)

    test "key order in the JSON text never changes the hash" do
      :rand.seed(:exsss, {1, 2, 3})

      for _ <- 1..300 do
        doc = random_object(3)

        assert doc |> shuffled_json() |> hash_of_json_text() ==
                 Canonical.sha256_of_canonical_json(doc)
      end
    end

    test "canonical text is a fixed point: decoding and encoding it again changes nothing" do
      :rand.seed(:exsss, {4, 5, 6})

      for _ <- 1..300 do
        text = 3 |> random_object() |> Canonical.canonical_json()
        assert text |> Jason.decode!() |> Canonical.canonical_json() == text
      end
    end
  end
end
