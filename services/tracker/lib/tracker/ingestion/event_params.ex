defmodule Tracker.Ingestion.EventParams do
  @moduledoc """
  Validates and normalizes the body of `POST /api/v1/events`.

  It is pure: no database, no clock beyond the ULID it may generate. The result is
  the event exactly as it will be stored in the inbox and hashed.

  ## Public body

  | field        | rule                                                                      |
  |--------------|---------------------------------------------------------------------------|
  | `id`         | optional ULID. Generated when missing (see below)                         |
  | `event`      | required, like `payment.completed`, at most 128 characters                |
  | `source`     | optional. The API key decides it; a different value is `:source_mismatch` |
  | `entity`     | required `{"type", "id"}`                                                 |
  | `timestamp`  | required RFC 3339 **with an explicit offset** (`Z` or `+hh:mm`)           |
  | `properties` | optional JSON object, default `{}`                                        |
  | `metadata`   | optional JSON object, default `{}`                                        |

  Any other field is rejected, so a typo never passes silently.

  ## Normalization

    * `source` is always the API key's source.
    * `timestamp` is converted to UTC and truncated to milliseconds, written as
      `Instant.toString` would in the event-store (`...:00Z`, `...:00.120Z`), so the
      text that is hashed is the text the event-store will give back.
    * `properties` and `metadata` default to `{}`, so the hash covers a complete event.

  The hash (`Tracker.Ingestion.Canonical`) covers this normalized event. It does
  not cover `received_at`, which the server generates later.

  ## When the client sends no `id`

  The server generates a ULID **from the event's `timestamp`**: the 48-bit time
  prefix of the id is the instant the event happened (in milliseconds), not the
  moment it arrived, followed by 80 random bits. Ids therefore sort by when events
  happened, which matches the timeline order, and a late event gets an early id.

  Because of the random part, each such request still gets a **new** id, so it can
  never be recognized as a retry: there is no idempotency without a client id. The
  result carries `id_generated: true` so the response can tell the client which id
  was assigned.

  A ULID cannot encode a time before 1970-01-01, so a server-generated id requires
  a `timestamp` from 1970 on. An event that brings its own id has no such limit.

  ## Limits shared with the event-store

  The event-store rejects (422, permanent) what the tracker would let through, so
  the tracker applies the same rules first: `properties` and `metadata` may have at
  most 4096 characters once serialized. Datomic counts UTF-16 code units, so an
  emoji counts as 2. The text measured is the canonical JSON, which is also what
  the worker sends. Canonical floats are written the way Java writes them (see
  `Tracker.Ingestion.Canonical`), so the event-store re-serializes exactly the same
  number of characters. Checked against the real event-store on 1500 random
  documents and 50,000 random doubles: no difference in length or verdict.
  """

  alias Tracker.Ingestion.{Canonical, Ulid}

  @max_text_length 4096
  @allowed_fields ~w(id event source entity timestamp properties metadata)

  # \A and \z, never ^ and $: in PCRE `$` also matches before a final newline.
  @event_type ~r/\A(?=.{1,128}\z)[a-z0-9_]+(\.[a-z0-9_]+)+\z/
  # Stricter than DateTime.from_iso8601/1, which also accepts a space instead of T,
  # offsets like -0300, and a bare +03.
  @rfc3339 ~r/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})\z/

  @type error :: %{field: String.t(), reason: String.t()}

  @type parsed :: %{
          event: map(),
          payload_hash: String.t(),
          id_generated: boolean()
        }

  @doc """
  Validates `body` (a decoded JSON term) for the API key whose source is `key_source`.

  Returns:

    * `{:ok, %{event: event, payload_hash: hash, id_generated: boolean}}`
    * `{:error, :source_mismatch}`: the body names a different `source` than the key
      (a `403`; checked before the field rules because it is about authorization)
    * `{:error, {:invalid, [%{field: _, reason: _}]}}`: every problem found, at once

  Options: `:id_generator`, a 1-arity function that receives the event's time in
  milliseconds since the epoch (default `Ulid.generate/1`).
  """
  @spec parse(term(), String.t(), keyword()) ::
          {:ok, parsed()} | {:error, :source_mismatch} | {:error, {:invalid, [error()]}}
  def parse(body, key_source, opts \\ [])

  def parse(body, key_source, opts) when is_map(body) and not is_struct(body) do
    if source_mismatch?(body, key_source) do
      {:error, :source_mismatch}
    else
      generator = Keyword.get(opts, :id_generator, &Ulid.generate/1)
      build(body, key_source, generator)
    end
  end

  def parse(_body, _key_source, _opts) do
    {:error, {:invalid, [%{field: "$", reason: "body must be a JSON object"}]}}
  end

  @doc """
  Renders an instant the way the event-store does: UTC, milliseconds, no fraction
  when it is zero (`2026-12-12T10:30:00Z`, `2026-12-12T10:30:00.120Z`).
  """
  @spec format_instant(DateTime.t()) :: String.t()
  def format_instant(%DateTime{} = datetime) do
    millis = DateTime.truncate(datetime, :millisecond)

    case millis.microsecond do
      {0, _} ->
        millis |> DateTime.truncate(:second) |> DateTime.to_iso8601()

      # DateTime prints as many fraction digits as the value's precision, so ".1" would
      # come out as ".1Z". Instant.toString always prints three, so pin the precision.
      {microseconds, _precision} ->
        DateTime.to_iso8601(%{millis | microsecond: {microseconds, 3}})
    end
  end

  @doc """
  The body of `PUT /internal/v1/events/{source}/{id}` for a stored inbox payload.

  `occurred_at` is the already-normalized `timestamp`; `received_at` is the instant
  the inbox row was created, reused unchanged on every retry.
  """
  @spec to_store_body(map(), String.t(), DateTime.t()) :: map()
  def to_store_body(event, payload_hash, %DateTime{} = received_at) do
    %{
      "id" => event["id"],
      "event" => event["event"],
      "source" => event["source"],
      "entity" => event["entity"],
      "occurred_at" => event["timestamp"],
      "received_at" => format_instant(received_at),
      "properties" => event["properties"],
      "metadata" => event["metadata"],
      "payload_hash" => payload_hash
    }
  end

  # --- parsing -----------------------------------------------------------------

  defp source_mismatch?(body, key_source) do
    case Map.fetch(body, "source") do
      {:ok, source} when is_binary(source) -> source != key_source
      _ -> false
    end
  end

  defp build(body, key_source, generator) do
    # The timestamp comes first: a generated id takes its time from it.
    {timestamp, timestamp_ms, timestamp_errors} = timestamp(body)
    {id, id_generated, id_errors} = id(body, timestamp_ms, generator)
    {event_type, event_errors} = event_type(body)
    {entity, entity_errors} = entity(body)
    {properties, properties_errors} = object(body, "properties")
    {metadata, metadata_errors} = object(body, "metadata")

    errors =
      unknown_fields(body) ++
        source_type_errors(body) ++
        id_errors ++
        event_errors ++
        entity_errors ++
        timestamp_errors ++
        properties_errors ++
        metadata_errors

    case errors do
      [] ->
        event = %{
          "id" => id,
          "event" => event_type,
          "source" => key_source,
          "entity" => entity,
          "timestamp" => timestamp,
          "properties" => properties,
          "metadata" => metadata
        }

        {:ok, %{event: event, payload_hash: Canonical.hash(event), id_generated: id_generated}}

      errors ->
        {:error, {:invalid, errors}}
    end
  end

  defp unknown_fields(body) do
    for key <- Map.keys(body), key not in @allowed_fields do
      %{field: field_name(key), reason: "is not allowed"}
    end
  end

  defp field_name(key) when is_binary(key), do: key
  defp field_name(key), do: inspect(key)

  defp source_type_errors(body) do
    case Map.fetch(body, "source") do
      {:ok, source} when not is_binary(source) ->
        [%{field: "source", reason: "must be a string"}]

      _ ->
        []
    end
  end

  # id: optional, a ULID when present. When missing it is generated from the event's
  # own time (`timestamp_ms`). If the timestamp itself is invalid there is nothing to
  # generate from, and that error is reported on `timestamp`.
  defp id(body, timestamp_ms, generator) do
    case Map.fetch(body, "id") do
      :error when is_nil(timestamp_ms) ->
        {nil, true, []}

      :error when timestamp_ms < 0 ->
        {nil, true,
         [
           %{
             field: "timestamp",
             reason: "must be 1970-01-01T00:00:00Z or later when the server generates the id"
           }
         ]}

      :error ->
        {generator.(timestamp_ms), true, []}

      {:ok, id} ->
        if Ulid.valid?(id) do
          {id, false, []}
        else
          {nil, false,
           [%{field: "id", reason: "must be a ULID (26 uppercase Crockford characters)"}]}
        end
    end
  end

  defp event_type(body) do
    case Map.fetch(body, "event") do
      :error ->
        {nil, [%{field: "event", reason: "is required"}]}

      {:ok, value} when is_binary(value) ->
        if Regex.match?(@event_type, value) do
          {value, []}
        else
          {nil,
           [
             %{
               field: "event",
               reason: "must look like payment.completed (at most 128 characters)"
             }
           ]}
        end

      {:ok, _} ->
        {nil, [%{field: "event", reason: "must be a string"}]}
    end
  end

  defp entity(body) do
    case Map.fetch(body, "entity") do
      :error ->
        {nil, [%{field: "entity", reason: "is required"}]}

      {:ok, entity} when is_map(entity) and not is_struct(entity) ->
        extras =
          for key <- Map.keys(entity), key not in ~w(type id) do
            %{field: "entity." <> field_name(key), reason: "is not allowed"}
          end

        {type, type_errors} = bounded_string(entity, "type", "entity.type", 64)
        {id, id_errors} = bounded_string(entity, "id", "entity.id", 128)
        errors = extras ++ type_errors ++ id_errors

        if errors == [], do: {%{"type" => type, "id" => id}, []}, else: {nil, errors}

      {:ok, _} ->
        {nil, [%{field: "entity", reason: "must be an object with type and id"}]}
    end
  end

  # Length in UTF-16 code units, like the event-store (malli) counts it.
  defp bounded_string(map, key, field, max) do
    case Map.fetch(map, key) do
      :error ->
        {nil, [%{field: field, reason: "is required"}]}

      {:ok, value} when is_binary(value) ->
        length = utf16_length(value)

        if length in 1..max//1 do
          {value, []}
        else
          {nil, [%{field: field, reason: "must have 1 to #{max} characters"}]}
        end

      {:ok, _} ->
        {nil, [%{field: field, reason: "must be a string"}]}
    end
  end

  defp timestamp(body) do
    case Map.fetch(body, "timestamp") do
      :error ->
        {nil, nil, [%{field: "timestamp", reason: "is required"}]}

      {:ok, value} ->
        case normalize_timestamp(value) do
          {:ok, text, millis} -> {text, millis, []}
          :error -> {nil, nil, [%{field: "timestamp", reason: timestamp_reason()}]}
        end
    end
  end

  defp timestamp_reason,
    do:
      "must be an RFC 3339 timestamp with an explicit offset, such as 2026-12-12T10:30:00Z or 2026-12-12T07:30:00-03:00"

  defp normalize_timestamp(value) when is_binary(value) do
    with true <- Regex.match?(@rfc3339, value),
         {:ok, datetime, _offset} <- DateTime.from_iso8601(value) do
      {:ok, format_instant(datetime), DateTime.to_unix(datetime, :millisecond)}
    else
      _ -> :error
    end
  end

  defp normalize_timestamp(_other), do: :error

  # properties / metadata: optional objects, limited by their serialized size.
  defp object(body, field) do
    case Map.fetch(body, field) do
      :error ->
        {%{}, []}

      {:ok, value} when is_map(value) and not is_struct(value) ->
        length = value |> Canonical.encode() |> utf16_length()

        if length <= @max_text_length do
          {value, []}
        else
          {nil,
           [
             %{
               field: field,
               reason:
                 "serialized JSON must be at most #{@max_text_length} characters (is #{length})"
             }
           ]}
        end

      {:ok, _} ->
        {nil, [%{field: field, reason: "must be a JSON object"}]}
    end
  end

  # Datomic counts UTF-16 code units (Java's String.length), not graphemes or bytes.
  defp utf16_length(text) do
    text |> :unicode.characters_to_binary(:utf8, :utf16) |> byte_size() |> div(2)
  end
end
