defmodule Tracker.LogFormatter do
  @moduledoc """
  Writes each log event as one line of JSON, for a log collector to read.

  Only these fields are written: time, level, service, message, and the metadata named in
  `@metadata_keys`. Nothing else the caller put in the metadata reaches the log, so a
  field cannot appear by accident. A message with newlines stays on one line, because the
  newline is escaped by the JSON encoding.
  """

  @metadata_keys [:request_id, :inbox_id]

  def format(%{level: level, msg: msg, meta: meta}, _config) do
    entry =
      %{
        time: format_time(meta),
        level: level,
        service: "tracker",
        message: format_message(msg)
      }
      |> put_metadata(meta)

    [encode(entry), ?\n]
  end

  defp encode(entry) do
    Jason.encode_to_iodata!(entry)
  rescue
    # Invalid UTF-8 or something the encoder does not know: log what can be said safely
    # instead of losing the line.
    _error ->
      Jason.encode_to_iodata!(%{
        time: entry.time,
        level: entry.level,
        service: "tracker",
        message: inspect(entry.message, limit: 200, printable_limit: 500)
      })
  end

  defp format_time(%{time: microseconds}) when is_integer(microseconds) do
    microseconds |> DateTime.from_unix!(:microsecond) |> DateTime.to_iso8601()
  end

  defp format_time(_meta), do: DateTime.utc_now() |> DateTime.to_iso8601()

  defp format_message({:string, chardata}), do: IO.chardata_to_string(chardata)
  defp format_message({:report, report}), do: inspect(report, limit: 50)

  defp format_message({format, args}) when is_list(args) do
    format |> :io_lib.format(args) |> IO.chardata_to_string()
  rescue
    _error -> inspect({format, args}, limit: 50)
  end

  defp put_metadata(entry, meta) do
    Enum.reduce(@metadata_keys, entry, fn key, acc ->
      case Map.get(meta, key) do
        nil -> acc
        value -> Map.put(acc, key, to_string(value))
      end
    end)
  end
end
