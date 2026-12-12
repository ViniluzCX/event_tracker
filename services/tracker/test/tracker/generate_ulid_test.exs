defmodule Tracker.GenerateUlidTest do
  use Tracker.DataCase, async: true

  defp generate_ulid!, do: Repo.query!("SELECT generate_ulid()").rows |> hd() |> hd()

  # The 48-bit millisecond time at the start of a 16-byte id.
  defp millis_of(<<millis::48, _random::80>>), do: millis

  test "returns a uuid" do
    ulid = generate_ulid!()

    assert byte_size(ulid) == 16
    assert {:ok, text} = Ecto.UUID.load(ulid)
    assert text =~ ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/
  end

  test "starts with the current time in milliseconds" do
    before = System.system_time(:millisecond)
    millis = millis_of(generate_ulid!())
    after_ = System.system_time(:millisecond)

    # the database and this test share a clock, give or take scheduling
    assert millis in (before - 2_000)..(after_ + 2_000)
  end

  test "ids made later sort after ids made earlier" do
    ids =
      for _ <- 1..40 do
        Process.sleep(2)
        generate_ulid!()
      end

    assert ids == Enum.sort(ids)
    assert ids |> Enum.map(&millis_of/1) |> Enum.dedup() |> length() > 30
  end

  test "the order of the text form matches the order of the bytes" do
    texts =
      for _ <- 1..20 do
        Process.sleep(2)

        {:ok, text} =
          Repo.query!("SELECT generate_ulid()").rows |> hd() |> hd() |> Ecto.UUID.load()

        text
      end

    assert texts == Enum.sort(texts)
  end

  test "ids made in the same query are all different" do
    %{rows: [[total, distinct]]} =
      Repo.query!(
        "SELECT count(*), count(DISTINCT generate_ulid()) FROM generate_series(1, 20000)"
      )

    assert total == 20_000
    assert distinct == 20_000
  end

  test "the random part really varies in every byte" do
    %{rows: rows} = Repo.query!("SELECT generate_ulid() FROM generate_series(1, 2000)")
    randoms = for [<<_time::48, random::binary-size(10)>>] <- rows, do: random

    for position <- 0..9 do
      distinct = randoms |> Enum.map(&:binary.at(&1, position)) |> Enum.uniq() |> length()
      assert distinct > 200, "byte #{position} had only #{distinct} different values"
    end
  end

  test "it is volatile, so a default evaluates it once per row" do
    %{rows: [[volatility]]} =
      Repo.query!("SELECT provolatile FROM pg_proc WHERE proname = 'generate_ulid'")

    assert volatility == "v"
  end

  test "the same moment gives a different id each time (the random part is not derived from time)" do
    %{rows: [[a, b]]} = Repo.query!("SELECT generate_ulid(), generate_ulid()")

    refute a == b
  end
end
