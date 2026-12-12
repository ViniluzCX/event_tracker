defmodule Tracker.Ingestion.UlidTest do
  use ExUnit.Case, async: true

  alias Tracker.Ingestion.Ulid

  test "has 26 Crockford characters" do
    ulid = Ulid.generate()

    assert String.length(ulid) == 26
    assert ulid =~ ~r/\A[0-9A-HJKMNP-TV-Z]{26}\z/
    assert Ulid.well_formed?(ulid)
  end

  test "the first 10 characters are the time, in base32" do
    assert String.slice(Ulid.generate_for_time(0), 0, 10) == "0000000000"
    assert String.slice(Ulid.generate_for_time(1), 0, 10) == "0000000001"
    assert String.slice(Ulid.generate_for_time(31), 0, 10) == "000000000Z"
    assert String.slice(Ulid.generate_for_time(32), 0, 10) == "0000000010"
    # computed independently (Python, same alphabet), not copied from this module
    assert String.slice(Ulid.generate_for_time(1_700_000_000_000), 0, 10) == "01HF7YAT00"
  end

  test "later times sort after earlier ones" do
    ids =
      for t <- [1_000, 2_000, 1_700_000_000_000, 1_700_000_000_001], do: Ulid.generate_for_time(t)

    assert ids == Enum.sort(ids)
  end

  test "ids are unique" do
    ids = for _ <- 1..10_000, do: Ulid.generate()

    assert length(Enum.uniq(ids)) == 10_000
  end

  describe "valid?/1" do
    test "accepts a well-formed ULID" do
      assert Ulid.well_formed?("01J9Z3K8M2Q4R6T8V0WXYZ1234")
    end

    test "rejects anything else" do
      for bad <- [
            "",
            "01J9Z3K8M2Q4R6T8V0WXYZ123",
            "01J9Z3K8M2Q4R6T8V0WXYZ12345",
            "01j9z3k8m2q4r6t8v0wxyz1234",
            "01J9Z3K8M2Q4R6T8V0WXYZ123I",
            "01J9Z3K8M2Q4R6T8V0WXYZ123U",
            "01J9Z3K8M2Q4R6T8V0WXYZ1234\n",
            "\n01J9Z3K8M2Q4R6T8V0WXYZ1234",
            nil,
            123,
            ["01J9Z3K8M2Q4R6T8V0WXYZ1234"]
          ] do
        refute Ulid.well_formed?(bad), inspect(bad)
      end
    end
  end
end
