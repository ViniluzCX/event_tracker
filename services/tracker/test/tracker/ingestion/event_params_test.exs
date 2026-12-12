defmodule Tracker.Ingestion.EventParamsTest do
  use ExUnit.Case, async: true

  alias Tracker.Ingestion.{Canonical, EventParams, Ulid}

  @source "payment-service"
  @ulid "01J9Z3K8M2Q4R6T8V0WXYZ1234"

  defp valid_body(overrides \\ %{}) do
    Map.merge(
      %{
        "event" => "payment.completed",
        "entity" => %{"type" => "payment", "id" => "payment-123"},
        "timestamp" => "2026-12-12T10:30:00Z"
      },
      overrides
    )
  end

  defp run_validation(body, opts \\ []),
    do: EventParams.validate_and_normalize(body, @source, opts)

  defp validate_ok!(body, opts \\ []) do
    assert {:ok, parsed} = run_validation(body, opts)
    parsed
  end

  defp validation_errors(body) do
    assert {:error, {:invalid, errors}} = run_validation(body)
    errors
  end

  defp error_fields(body), do: body |> validation_errors() |> Enum.map(& &1.field) |> Enum.sort()

  # A properties map whose canonical JSON has exactly `n` characters:
  # {"k":"xxx"} is 8 characters of structure plus the value.
  defp props_of_length(n), do: %{"k" => String.duplicate("x", n - 8)}

  describe "a minimal valid event" do
    test "is completed and normalized" do
      parsed = validate_ok!(valid_body(%{"id" => @ulid}))

      assert parsed.event == %{
               "id" => @ulid,
               "event" => "payment.completed",
               "source" => @source,
               "entity" => %{"type" => "payment", "id" => "payment-123"},
               "timestamp" => "2026-12-12T10:30:00Z",
               "properties" => %{},
               "metadata" => %{}
             }

      assert parsed.id_generated == false
      assert parsed.payload_hash =~ ~r/\Asha256:[0-9a-f]{64}\z/
      assert parsed.payload_hash == Canonical.sha256_of_canonical_json(parsed.event)
    end

    test "keeps properties and metadata" do
      parsed =
        validate_ok!(
          valid_body(%{
            "id" => @ulid,
            "properties" => %{"amount" => 15_000},
            "metadata" => %{"environment" => "production"}
          })
        )

      assert parsed.event["properties"] == %{"amount" => 15_000}
      assert parsed.event["metadata"] == %{"environment" => "production"}
    end
  end

  describe "source" do
    test "comes from the API key when the body omits it" do
      assert validate_ok!(valid_body(%{"id" => @ulid})).event["source"] == @source
    end

    test "may be repeated in the body if it matches the key" do
      assert validate_ok!(valid_body(%{"id" => @ulid, "source" => @source})).event["source"] ==
               @source
    end

    test "a different source is an authorization problem, not a validation one" do
      assert run_validation(valid_body(%{"source" => "other-service"})) ==
               {:error, :source_mismatch}
    end

    test "the mismatch wins over other problems, so nothing else is revealed" do
      assert run_validation(%{"source" => "other-service", "event" => 5}) ==
               {:error, :source_mismatch}
    end

    test "must be a string" do
      assert error_fields(valid_body(%{"source" => 5})) == ["source"]
    end
  end

  describe "id" do
    test "a client id is kept and the hash is stable for a retry" do
      a = validate_ok!(valid_body(%{"id" => @ulid}))
      b = validate_ok!(valid_body(%{"id" => @ulid}))

      assert a.id_generated == false
      assert a.payload_hash == b.payload_hash
    end

    test "must be an uppercase ULID" do
      for bad <- ["abc", String.downcase(@ulid), @ulid <> "\n", 123, nil, ["x"]] do
        assert error_fields(valid_body(%{"id" => bad})) == ["id"], inspect(bad)
      end
    end
  end

  describe "generated id (the client sent none)" do
    test "is a valid ULID flagged as generated" do
      parsed = validate_ok!(valid_body())

      assert Ulid.well_formed?(parsed.event["id"])
      assert parsed.id_generated == true
    end

    test "takes its time from the event's timestamp, not from the clock" do
      # prefixes computed independently (Python), not by this code
      assert String.slice(validate_ok!(valid_body()).event["id"], 0, 10) == "01M9MWTV20"

      parsed = validate_ok!(valid_body(%{"timestamp" => "2026-12-12T10:30:00.123Z"}))
      assert String.slice(parsed.event["id"], 0, 10) == "01M9MWTV5V"
    end

    test "uses the instant in UTC, whatever offset was written" do
      zulu = validate_ok!(valid_body(%{"timestamp" => "2026-12-12T10:30:00Z"}))
      brazil = validate_ok!(valid_body(%{"timestamp" => "2026-12-12T07:30:00-03:00"}))

      assert String.slice(zulu.event["id"], 0, 10) == String.slice(brazil.event["id"], 0, 10)
    end

    test "passes the event time in milliseconds to the generator" do
      parsed = validate_ok!(valid_body(), id_generator: fn ms -> "FAKE-#{ms}" end)

      assert parsed.event["id"] == "FAKE-1797071400000"
    end

    test "ids sort in the order events happened, even if they arrive in another order" do
      early = validate_ok!(valid_body(%{"timestamp" => "2026-12-12T09:00:00Z"})).event["id"]
      late = validate_ok!(valid_body(%{"timestamp" => "2026-12-12T10:00:00Z"})).event["id"]

      assert early < late
    end

    test "each request without an id gets a new one (no idempotency without a client id)" do
      a = validate_ok!(valid_body())
      b = validate_ok!(valid_body())

      refute a.event["id"] == b.event["id"]
      refute a.payload_hash == b.payload_hash
    end

    test "the timestamp is read only once, so the generator gets exactly its milliseconds" do
      parsed =
        validate_ok!(valid_body(%{"timestamp" => "1970-01-01T00:00:00Z"}),
          id_generator: &"T#{&1}"
        )

      assert parsed.event["id"] == "T0"
    end

    test "a time before 1970 cannot be a ULID: rejected only when the server must generate" do
      before_epoch = valid_body(%{"timestamp" => "1969-12-31T23:59:59Z"})

      assert [%{field: "timestamp", reason: reason}] = validation_errors(before_epoch)
      assert reason =~ "1970"

      assert validate_ok!(Map.put(before_epoch, "id", @ulid)).event["timestamp"] ==
               "1969-12-31T23:59:59Z"
    end

    test "with an invalid timestamp the only error is on the timestamp" do
      assert error_fields(valid_body(%{"timestamp" => "yesterday"})) == ["timestamp"]
    end
  end

  describe "timestamp" do
    defp normalized_timestamp_of(timestamp),
      do: validate_ok!(valid_body(%{"id" => @ulid, "timestamp" => timestamp})).event["timestamp"]

    test "UTC is kept" do
      assert normalized_timestamp_of("2026-12-12T10:30:00Z") == "2026-12-12T10:30:00Z"
    end

    test "an explicit offset is converted to UTC" do
      assert normalized_timestamp_of("2026-12-12T07:30:00-03:00") == "2026-12-12T10:30:00Z"
      assert normalized_timestamp_of("2026-12-12T16:00:00+05:30") == "2026-12-12T10:30:00Z"
    end

    test "conversion can change the date" do
      assert normalized_timestamp_of("2026-12-12T23:30:00-03:00") == "2026-12-13T02:30:00Z"
      assert normalized_timestamp_of("2026-01-01T00:30:00+02:00") == "2025-12-31T22:30:00Z"
    end

    test "is truncated, not rounded, to milliseconds" do
      assert normalized_timestamp_of("2026-12-12T10:30:00.123456Z") == "2026-12-12T10:30:00.123Z"
      assert normalized_timestamp_of("2026-12-12T10:30:00.9999Z") == "2026-12-12T10:30:00.999Z"

      assert normalized_timestamp_of("2026-12-12T10:30:00.123456789Z") ==
               "2026-12-12T10:30:00.123Z"
    end

    test "is written like the event-store writes an instant" do
      assert normalized_timestamp_of("2026-12-12T10:30:00.000Z") == "2026-12-12T10:30:00Z"
      assert normalized_timestamp_of("2026-12-12T10:30:00.0004Z") == "2026-12-12T10:30:00Z"
      assert normalized_timestamp_of("2026-12-12T10:30:00.100Z") == "2026-12-12T10:30:00.100Z"
      assert normalized_timestamp_of("2026-12-12T10:30:00.1Z") == "2026-12-12T10:30:00.100Z"
      assert normalized_timestamp_of("2026-12-12T10:30:00.05Z") == "2026-12-12T10:30:00.050Z"
    end

    test "the same instant written in different zones hashes the same" do
      hashes =
        for ts <- [
              "2026-12-12T10:30:00Z",
              "2026-12-12T07:30:00-03:00",
              "2026-12-12T16:00:00+05:30",
              "2026-12-12T10:30:00.000Z",
              "2026-12-12T10:30:00.0004Z"
            ] do
          validate_ok!(valid_body(%{"id" => @ulid, "timestamp" => ts})).payload_hash
        end

      assert length(Enum.uniq(hashes)) == 1
    end

    test "different instants hash differently" do
      a = validate_ok!(valid_body(%{"id" => @ulid, "timestamp" => "2026-12-12T10:30:00Z"}))
      b = validate_ok!(valid_body(%{"id" => @ulid, "timestamp" => "2026-12-12T10:30:00.001Z"}))

      refute a.payload_hash == b.payload_hash
    end

    test "an explicit offset is mandatory" do
      for bad <- [
            "2026-12-12T10:30:00",
            "2026-12-12T10:30:00.123",
            "2026-12-12"
          ] do
        assert error_fields(valid_body(%{"id" => @ulid, "timestamp" => bad})) == ["timestamp"],
               bad
      end
    end

    test "only strict RFC 3339 is accepted" do
      for bad <- [
            "2026-12-12 10:30:00Z",
            "2026-12-12t10:30:00z",
            "2026-12-12T10:30:00-0300",
            "2026-12-12T10:30:00+03",
            "2026-12-12T10:30:00Z\n",
            "2026-12-12T10:30Z",
            "yesterday",
            ""
          ] do
        assert error_fields(valid_body(%{"id" => @ulid, "timestamp" => bad})) == ["timestamp"],
               inspect(bad)
      end
    end

    test "impossible dates and times are rejected" do
      for bad <- [
            "2026-13-12T10:30:00Z",
            "2026-02-30T10:30:00Z",
            "2026-12-12T24:00:00Z",
            "2026-12-12T23:59:60Z",
            "2026-12-12T10:60:00Z"
          ] do
        assert error_fields(valid_body(%{"id" => @ulid, "timestamp" => bad})) == ["timestamp"],
               bad
      end
    end

    test "must be a string, and is required" do
      assert error_fields(valid_body(%{"id" => @ulid, "timestamp" => 1_797_071_400})) == [
               "timestamp"
             ]

      assert error_fields(valid_body(%{"id" => @ulid, "timestamp" => nil})) == ["timestamp"]
      assert error_fields(Map.delete(valid_body(%{"id" => @ulid}), "timestamp")) == ["timestamp"]
    end
  end

  describe "event type" do
    test "accepts dotted lowercase names up to 128 characters" do
      long = "a." <> String.duplicate("b", 126)
      assert byte_size(long) == 128

      assert validate_ok!(valid_body(%{"id" => @ulid, "event" => long})).event["event"] == long
    end

    test "rejects the rest" do
      too_long = "a." <> String.duplicate("b", 127)

      for bad <- [
            "payment",
            "Payment.Completed",
            "payment completed",
            "payment.completed\n",
            ".payment",
            "payment.",
            "",
            too_long,
            5,
            nil
          ] do
        assert error_fields(valid_body(%{"id" => @ulid, "event" => bad})) == ["event"],
               inspect(bad)
      end
    end

    test "is required" do
      assert error_fields(Map.delete(valid_body(%{"id" => @ulid}), "event")) == ["event"]
    end
  end

  describe "entity" do
    test "must have exactly type and id, both strings of the right length" do
      assert error_fields(valid_body(%{"id" => @ulid, "entity" => %{"type" => "payment"}})) == [
               "entity.id"
             ]

      assert error_fields(valid_body(%{"id" => @ulid, "entity" => %{"id" => "p1"}})) == [
               "entity.type"
             ]

      assert error_fields(valid_body(%{"id" => @ulid, "entity" => %{"type" => "", "id" => "p1"}})) ==
               ["entity.type"]

      assert error_fields(valid_body(%{"id" => @ulid, "entity" => %{"type" => "a", "id" => 7}})) ==
               ["entity.id"]

      assert error_fields(
               valid_body(%{"id" => @ulid, "entity" => %{"type" => "a", "id" => "b", "x" => 1}})
             ) ==
               ["entity.x"]
    end

    test "length limits are 64 and 128" do
      ok = %{"type" => String.duplicate("t", 64), "id" => String.duplicate("i", 128)}
      assert {:ok, _} = run_validation(valid_body(%{"id" => @ulid, "entity" => ok}))

      assert error_fields(
               valid_body(%{
                 "id" => @ulid,
                 "entity" => %{ok | "type" => String.duplicate("t", 65)}
               })
             ) ==
               ["entity.type"]

      assert error_fields(
               valid_body(%{
                 "id" => @ulid,
                 "entity" => %{ok | "id" => String.duplicate("i", 129)}
               })
             ) ==
               ["entity.id"]
    end

    test "must be an object, and is required" do
      assert error_fields(valid_body(%{"id" => @ulid, "entity" => "payment-123"})) == ["entity"]
      assert error_fields(valid_body(%{"id" => @ulid, "entity" => nil})) == ["entity"]
      assert error_fields(Map.delete(valid_body(%{"id" => @ulid}), "entity")) == ["entity"]
    end
  end

  describe "properties and metadata" do
    test "must be objects when present" do
      for bad <- [[1, 2], "text", 5, nil, true] do
        assert error_fields(valid_body(%{"id" => @ulid, "properties" => bad})) == ["properties"],
               inspect(bad)

        assert error_fields(valid_body(%{"id" => @ulid, "metadata" => bad})) == ["metadata"],
               inspect(bad)
      end
    end

    test "exactly 4096 serialized characters is accepted, 4097 is not" do
      assert {:ok, _} =
               run_validation(valid_body(%{"id" => @ulid, "properties" => props_of_length(4096)}))

      assert error_fields(valid_body(%{"id" => @ulid, "properties" => props_of_length(4097)})) ==
               [
                 "properties"
               ]

      assert {:ok, _} =
               run_validation(valid_body(%{"id" => @ulid, "metadata" => props_of_length(4096)}))

      assert error_fields(valid_body(%{"id" => @ulid, "metadata" => props_of_length(4097)})) == [
               "metadata"
             ]
    end

    test "the reason says how big it is" do
      assert [%{reason: reason}] =
               validation_errors(
                 valid_body(%{"id" => @ulid, "properties" => props_of_length(4100)})
               )

      assert reason =~ "at most 4096 characters (is 4100)"
    end

    test "characters are UTF-16 units, as Datomic counts them: an emoji is 2" do
      emoji = fn n -> %{"k" => String.duplicate("😀", n)} end

      # {"k":"..."} is 8 characters of structure, so 2044 emoji = 4088 + 8 = 4096
      assert {:ok, _} = run_validation(valid_body(%{"id" => @ulid, "properties" => emoji.(2044)}))

      assert error_fields(valid_body(%{"id" => @ulid, "properties" => emoji.(2045)})) == [
               "properties"
             ]
    end

    test "graphemes do not matter, only UTF-16 units: a combining accent counts" do
      # "e" + U+0301 is ONE grapheme but TWO UTF-16 units
      accented = fn n -> %{"k" => String.duplicate("é", n)} end

      assert {:ok, _} =
               run_validation(valid_body(%{"id" => @ulid, "properties" => accented.(2044)}))

      assert error_fields(valid_body(%{"id" => @ulid, "properties" => accented.(2045)})) == [
               "properties"
             ]
    end

    test "the size is measured on the canonical JSON, which is what the worker sends" do
      # 1.0 is written as 1 and spaces do not exist, so these two have the same size
      assert Canonical.canonical_json(%{"a" => 1.0}) == Canonical.canonical_json(%{"a" => 1})
    end

    test "both can be reported at once" do
      assert error_fields(
               valid_body(%{
                 "id" => @ulid,
                 "properties" => props_of_length(5000),
                 "metadata" => props_of_length(5000)
               })
             ) == ["metadata", "properties"]
    end
  end

  describe "the hash" do
    test "is the same however the client wrote the event" do
      a =
        validate_ok!(%{
          "id" => @ulid,
          "event" => "payment.completed",
          "entity" => %{"type" => "payment", "id" => "payment-123"},
          "timestamp" => "2026-12-12T10:30:00Z",
          "properties" => %{"amount" => 15_000, "fee" => 1.5}
        })

      b =
        validate_ok!(%{
          "properties" => %{"fee" => 1.50, "amount" => 1.5e4},
          "timestamp" => "2026-12-12T07:30:00.000-03:00",
          "entity" => %{"id" => "payment-123", "type" => "payment"},
          "event" => "payment.completed",
          "source" => @source,
          "metadata" => %{},
          "id" => @ulid
        })

      assert a.payload_hash == b.payload_hash
    end

    test "changes when any value changes" do
      base = validate_ok!(valid_body(%{"id" => @ulid}))

      for changed <- [
            valid_body(%{"id" => "01J9Z3K8M2Q4R6T8V0WXYZ9999"}),
            valid_body(%{"id" => @ulid, "event" => "payment.failed"}),
            valid_body(%{
              "id" => @ulid,
              "entity" => %{"type" => "payment", "id" => "payment-124"}
            }),
            valid_body(%{"id" => @ulid, "timestamp" => "2026-12-12T10:30:01Z"}),
            valid_body(%{"id" => @ulid, "properties" => %{"a" => 1}}),
            valid_body(%{"id" => @ulid, "metadata" => %{"a" => 1}})
          ] do
        refute validate_ok!(changed).payload_hash == base.payload_hash, inspect(changed)
      end
    end

    test "depends on the key's source: the same body from another source is another event" do
      {:ok, a} = EventParams.validate_and_normalize(valid_body(%{"id" => @ulid}), "service-a")
      {:ok, b} = EventParams.validate_and_normalize(valid_body(%{"id" => @ulid}), "service-b")

      refute a.payload_hash == b.payload_hash
    end
  end

  describe "invalid bodies" do
    test "unknown fields are rejected" do
      assert error_fields(valid_body(%{"id" => @ulid, "surprise" => 1})) == ["surprise"]
    end

    test "every problem is reported at once" do
      assert error_fields(%{
               "event" => "x",
               "entity" => 1,
               "timestamp" => "never",
               "extra" => true
             }) ==
               ["entity", "event", "extra", "timestamp"]
    end

    test "an empty object lists the required fields" do
      assert error_fields(%{}) == ["entity", "event", "timestamp"]
    end

    test "a body that is not an object" do
      for bad <- [[1, 2], "text", 5, nil, true] do
        assert run_validation(bad) ==
                 {:error, {:invalid, [%{field: "$", reason: "body must be a JSON object"}]}}
      end
    end
  end

  describe "format_instant/1" do
    test "renders UTC with milliseconds, and no fraction when it is zero" do
      assert EventParams.format_instant_for_event_store(~U[2026-12-12 10:30:00Z]) ==
               "2026-12-12T10:30:00Z"

      assert EventParams.format_instant_for_event_store(~U[2026-12-12 10:30:00.120Z]) ==
               "2026-12-12T10:30:00.120Z"

      assert EventParams.format_instant_for_event_store(~U[2026-12-12 10:30:00.123456Z]) ==
               "2026-12-12T10:30:00.123Z"

      assert EventParams.format_instant_for_event_store(~U[2026-12-12 10:30:00.000900Z]) ==
               "2026-12-12T10:30:00Z"
    end
  end

  describe "to_store_body/3" do
    @received_at ~U[2026-12-12 10:30:02.456789Z]

    test "builds the event-store PUT body from the stored payload" do
      %{event: event, payload_hash: hash} = validate_ok!(valid_body(%{"id" => @ulid}))

      assert EventParams.build_event_store_put_body(event, hash, @received_at) == %{
               "id" => @ulid,
               "event" => "payment.completed",
               "source" => @source,
               "entity" => %{"type" => "payment", "id" => "payment-123"},
               "occurred_at" => "2026-12-12T10:30:00Z",
               "received_at" => "2026-12-12T10:30:02.456Z",
               "properties" => %{},
               "metadata" => %{},
               "payload_hash" => hash
             }
    end

    test "occurred_at is exactly the normalized timestamp the hash was computed from" do
      %{event: event, payload_hash: hash} =
        validate_ok!(valid_body(%{"id" => @ulid, "timestamp" => "2026-12-12T07:30:00.5-03:00"}))

      store_body = EventParams.build_event_store_put_body(event, hash, @received_at)

      assert store_body["occurred_at"] == "2026-12-12T10:30:00.500Z"
      assert store_body["occurred_at"] == event["timestamp"]
    end

    test "has the shape the event-store validates, and only those fields" do
      %{event: event, payload_hash: hash} = validate_ok!(valid_body(%{"id" => @ulid}))
      store_body = EventParams.build_event_store_put_body(event, hash, @received_at)

      assert store_body |> Map.keys() |> Enum.sort() ==
               ~w(entity event id metadata occurred_at payload_hash properties received_at source)

      assert store_body["id"] =~ ~r/\A[0-9A-HJKMNP-TV-Z]{26}\z/
      assert store_body["source"] =~ ~r/\A[a-z0-9._-]{1,64}\z/
      assert store_body["payload_hash"] =~ ~r/\Asha256:[0-9a-f]{64}\z/
      assert {:ok, _, 0} = DateTime.from_iso8601(store_body["occurred_at"])
      assert {:ok, _, 0} = DateTime.from_iso8601(store_body["received_at"])
    end

    test "the body is encodable as JSON" do
      %{event: event, payload_hash: hash} = validate_ok!(valid_body(%{"id" => @ulid}))

      assert {:ok, _json} =
               event
               |> EventParams.build_event_store_put_body(hash, @received_at)
               |> Jason.encode()
    end
  end
end
