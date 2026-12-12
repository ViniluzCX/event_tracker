defmodule Tracker.Ingestion.Canonical do
  @moduledoc """
  Canonical JSON and the `payload_hash` computed from it.

  Two events that mean the same thing must hash the same, even if the client
  wrote their JSON differently (key order, spaces, `1` vs `1.0` vs `1e2`).
  Two events that differ in any value must hash differently.

  The input is a term decoded from JSON (string keys, lists, binaries, numbers,
  booleans and `nil`). The rules:

    * objects: keys sorted by their UTF-8 bytes (which is code point order),
      recursively, including objects inside arrays;
    * arrays keep their order;
    * integers stay integers;
    * a float with an integral value becomes an integer (`1.0`, `1e2` -> `1`, `100`,
      and `-0.0` -> `0`), as long as it is below 2^53, where doubles are exact;
    * any other float uses the shortest text that reads back as the same number
      (`0.10` -> `0.1`);
    * `nil` is kept: `{"a":null}` is not the same as `{}`;
    * no whitespace; strings escape only what JSON requires.

  Known limits, on purpose:

    * No Unicode normalization: a composed `é` and `e` + combining accent are
      different strings and hash differently.
    * If a JSON object repeats a key, the decoder keeps the last one, so that is
      the value that is hashed.
    * Floats of 2^53 or more are not converted to integers; they keep the short
      float form (`1.0e300`). This differs from RFC 8785, which this module does
      not claim to implement.

  The numeric rules run on data that already passed schema validation, so
  they only ever touch numbers inside the free-form `properties` and `metadata`.
  """

  # Doubles represent every integer exactly up to 2^53.
  @max_exact_integer 9_007_199_254_740_992.0

  @doc "The canonical JSON text of a decoded JSON term."
  @spec encode(term()) :: String.t()
  def encode(term), do: term |> to_iodata() |> IO.iodata_to_binary()

  @doc """
  `\"sha256:\" <> lowercase hex` of the canonical JSON text.

  This is the `payload_hash` the event-store stores and compares by equality.
  """
  @spec hash(term()) :: String.t()
  def hash(term) do
    digest = :crypto.hash(:sha256, encode(term))
    "sha256:" <> Base.encode16(digest, case: :lower)
  end

  defp to_iodata(nil), do: "null"
  defp to_iodata(true), do: "true"
  defp to_iodata(false), do: "false"
  defp to_iodata(value) when is_binary(value), do: Jason.encode!(value)
  defp to_iodata(value) when is_integer(value), do: Integer.to_string(value)
  defp to_iodata(value) when is_float(value), do: float_to_iodata(value)

  defp to_iodata(value) when is_list(value) do
    [?[, value |> Enum.map(&to_iodata/1) |> Enum.intersperse(?,), ?]]
  end

  defp to_iodata(value) when is_map(value) and not is_struct(value) do
    # The explicit sort matters: the VM only happens to iterate small maps (up to
    # 32 keys) in key order. Larger maps come out in an unspecified order.
    members =
      value
      |> Enum.map(fn
        {key, val} when is_binary(key) -> {key, val}
        {key, _val} -> raise ArgumentError, "object keys must be strings, got: #{inspect(key)}"
      end)
      |> Enum.sort_by(fn {key, _val} -> key end)
      |> Enum.map(fn {key, val} -> [Jason.encode!(key), ?:, to_iodata(val)] end)
      |> Enum.intersperse(?,)

    [?{, members, ?}]
  end

  defp to_iodata(other) do
    raise ArgumentError, "not a JSON value: #{inspect(other)}"
  end

  defp float_to_iodata(value) do
    if value == Float.round(value) and abs(value) < @max_exact_integer do
      value |> trunc() |> Integer.to_string()
    else
      :erlang.float_to_binary(value, [:short])
    end
  end
end
