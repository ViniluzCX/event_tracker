defmodule Tracker.Ingestion.EventParams do
  @moduledoc false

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
  @spec validate_and_normalize(term(), String.t(), keyword()) ::
          {:ok, parsed()} | {:error, :source_mismatch} | {:error, {:invalid, [error()]}}
  def validate_and_normalize(body, key_source, opts \\ [])

  def validate_and_normalize(body, key_source, opts) when is_map(body) and not is_struct(body) do
    if source_mismatch?(body, key_source) do
      {:error, :source_mismatch}
    else
      generator = Keyword.get(opts, :id_generator, &Ulid.generate_for_time/1)
      build_normalized_event(body, key_source, generator)
    end
  end

  def validate_and_normalize(_body, _key_source, _opts) do
    {:error, {:invalid, [%{field: "$", reason: "body must be a JSON object"}]}}
  end

  @doc """
  Renders an instant the way the event-store does: UTC, milliseconds, no fraction
  when it is zero (`2026-12-12T10:30:00Z`, `2026-12-12T10:30:00.120Z`).
  """
  @spec format_instant_for_event_store(DateTime.t()) :: String.t()
  def format_instant_for_event_store(%DateTime{} = datetime) do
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
  @spec build_event_store_put_body(map(), String.t(), DateTime.t()) :: map()
  def build_event_store_put_body(event, payload_hash, %DateTime{} = received_at) do
    %{
      "id" => event["id"],
      "event" => event["event"],
      "source" => event["source"],
      "entity" => event["entity"],
      "occurred_at" => event["timestamp"],
      "received_at" => format_instant_for_event_store(received_at),
      "properties" => event["properties"],
      "metadata" => event["metadata"],
      "payload_hash" => payload_hash
    }
  end

  # --- parsing -----------------------------------------------------------------

  defp source_mismatch?(body, key_source) do
    case Map.fetch(body, "source") do
      {:ok, source} when is_binary(source) ->
        source != key_source

      _ ->
        false
    end
  end

  defp build_normalized_event(body, key_source, generator) do
    # The timestamp comes first: a generated id takes its time from it.
    {timestamp, timestamp_ms, timestamp_errors} = validate_and_normalize_timestamp(body)
    {id, id_generated, id_errors} = validate_or_generate_id(body, timestamp_ms, generator)
    {event_type, event_errors} = validate_event_type(body)
    {entity, entity_errors} = validate_entity(body)
    {properties, properties_errors} = validate_json_object(body, "properties")
    {metadata, metadata_errors} = validate_json_object(body, "metadata")

    errors =
      find_unknown_fields(body) ++
        validate_source_is_string(body) ++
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

        {:ok,
         %{
           event: event,
           payload_hash: Canonical.sha256_of_canonical_json(event),
           id_generated: id_generated
         }}

      errors ->
        {:error, {:invalid, errors}}
    end
  end

  defp find_unknown_fields(body) do
    for key <- Map.keys(body), key not in @allowed_fields do
      %{field: field_name_for_error(key), reason: "is not allowed"}
    end
  end

  defp field_name_for_error(key) when is_binary(key), do: key
  defp field_name_for_error(key), do: inspect(key)

  defp validate_source_is_string(body) do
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
  defp validate_or_generate_id(body, timestamp_ms, generator) do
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
        if Ulid.well_formed?(id) do
          {id, false, []}
        else
          {nil, false,
           [%{field: "id", reason: "must be a ULID (26 uppercase Crockford characters)"}]}
        end
    end
  end

  defp validate_event_type(body) do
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

  defp validate_entity(body) do
    case Map.fetch(body, "entity") do
      :error ->
        {nil, [%{field: "entity", reason: "is required"}]}

      {:ok, entity} when is_map(entity) and not is_struct(entity) ->
        extras =
          for key <- Map.keys(entity), key not in ~w(type id) do
            %{field: "entity." <> field_name_for_error(key), reason: "is not allowed"}
          end

        {type, type_errors} = validate_string_length(entity, "type", "entity.type", 64)
        {id, id_errors} = validate_string_length(entity, "id", "entity.id", 128)
        errors = extras ++ type_errors ++ id_errors

        if errors == [], do: {%{"type" => type, "id" => id}, []}, else: {nil, errors}

      {:ok, _} ->
        {nil, [%{field: "entity", reason: "must be an object with type and id"}]}
    end
  end

  # Length in UTF-16 code units, like the event-store (malli) counts it.
  defp validate_string_length(map, key, field, max) do
    case Map.fetch(map, key) do
      :error ->
        {nil, [%{field: field, reason: "is required"}]}

      {:ok, value} when is_binary(value) ->
        length = utf16_code_unit_count(value)

        if length in 1..max//1 do
          {value, []}
        else
          {nil, [%{field: field, reason: "must have 1 to #{max} characters"}]}
        end

      {:ok, _} ->
        {nil, [%{field: field, reason: "must be a string"}]}
    end
  end

  defp validate_and_normalize_timestamp(body) do
    case Map.fetch(body, "timestamp") do
      :error ->
        {nil, nil, [%{field: "timestamp", reason: "is required"}]}

      {:ok, value} ->
        case normalize_timestamp_to_utc_millis(value) do
          {:ok, text, millis} -> {text, millis, []}
          :error -> {nil, nil, [%{field: "timestamp", reason: timestamp_error_reason()}]}
        end
    end
  end

  defp timestamp_error_reason,
    do:
      "must be an RFC 3339 timestamp with an explicit offset, such as 2026-12-12T10:30:00Z or 2026-12-12T07:30:00-03:00"

  defp normalize_timestamp_to_utc_millis(value) when is_binary(value) do
    case Regex.match?(@rfc3339, value) do
      true ->
        parse_rfc3339_to_utc_millis(value)

      false ->
        :error
    end
  end

  defp normalize_timestamp_to_utc_millis(_other), do: :error

  defp parse_rfc3339_to_utc_millis(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} ->
        {:ok, format_instant_for_event_store(datetime), DateTime.to_unix(datetime, :millisecond)}

      {:error, _reason} ->
        :error
    end
  end

  # properties / metadata: optional objects, limited by their serialized size.
  defp validate_json_object(body, field) do
    case Map.fetch(body, field) do
      :error ->
        {%{}, []}

      {:ok, value} when is_map(value) and not is_struct(value) ->
        length = value |> Canonical.canonical_json() |> utf16_code_unit_count()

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
  defp utf16_code_unit_count(text) do
    text |> :unicode.characters_to_binary(:utf8, :utf16) |> byte_size() |> div(2)
  end
end
