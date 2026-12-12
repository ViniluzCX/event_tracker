defmodule Tracker.Ingestion.Canonical do
  @moduledoc """
  Canonical JSON and the `payload_hash` computed from it, so the same event written
  differently always hashes the same.

  Keys are sorted recursively, arrays keep their order, integral floats below 2^53
  become integers, other floats are written like Java's `Double.toString` (the
  event-store re-serializes numbers that way), and `nil` is kept.

  Not normalized: Unicode forms. A repeated key keeps the last value.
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
      java_double(value)
    end
  end

  # java.lang.Double.toString: shortest digits, plain notation when
  # 10^-3 <= |value| < 10^7, otherwise d.dddE<exponent> (no plus sign).
  defp java_double(value) do
    sign = if value < 0, do: "-", else: ""
    {digits, exponent} = shortest_digits(abs(value))

    sign <>
      if exponent in -3..6//1 do
        plain(digits, exponent)
      else
        scientific(digits, exponent)
      end
  end

  # {digits, x} where the value is d1.d2d3... * 10^x and `digits` has no leading or
  # trailing zeros. Read from Erlang's shortest representation ("123.45", "1.0e-7").
  defp shortest_digits(value) do
    [mantissa | rest] = value |> :erlang.float_to_binary([:short]) |> String.split("e")
    exponent = rest |> List.first("0") |> String.to_integer()
    [int_part, frac_part] = String.split(mantissa, ".")

    all_digits = int_part <> frac_part
    leading_zeros = byte_size(all_digits) - byte_size(String.trim_leading(all_digits, "0"))
    digits = all_digits |> String.trim_leading("0") |> String.trim_trailing("0")

    {digits, byte_size(int_part) - 1 + exponent - leading_zeros}
  end

  defp plain(digits, exponent) when exponent >= 0 do
    int_length = exponent + 1
    padded = String.pad_trailing(digits, int_length, "0")
    {int_part, frac_part} = String.split_at(padded, int_length)

    int_part <> "." <> if(frac_part == "", do: "0", else: frac_part)
  end

  defp plain(digits, exponent) do
    "0." <> String.duplicate("0", -exponent - 1) <> digits
  end

  defp scientific(digits, exponent) do
    {first, rest} = String.split_at(digits, 1)

    first <> "." <> if(rest == "", do: "0", else: rest) <> "E" <> Integer.to_string(exponent)
  end
end
