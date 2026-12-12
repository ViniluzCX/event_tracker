defmodule Tracker.Ingestion.Ulid do
  @moduledoc """
  ULID: 26 characters of Crockford base32, sortable by time.

      01J9Z3K8M2 Q4R6T8V0WXYZ1234
      |-- time --| |--- random ---|
        48 bits         80 bits

  Used to give an id to events that arrive without one. Ids generated in the same
  millisecond are not ordered among themselves (the ULID spec's optional
  "monotonic" mode is not needed here).
  """

  import Bitwise

  # Crockford base32: no I, L, O or U, so ids are hard to misread.
  @alphabet "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

  # \A and \z, not ^ and $: $ also matches before a final newline.
  @pattern ~r/\A[0-9A-HJKMNP-TV-Z]{26}\z/

  @doc "A new ULID for `time_ms` (default: now)."
  @spec generate(non_neg_integer()) :: String.t()
  def generate(time_ms \\ System.system_time(:millisecond)) do
    <<random::80>> = :crypto.strong_rand_bytes(10)
    encode(time_ms, 10) <> encode(random, 16)
  end

  @doc "Whether `value` is a well-formed ULID (26 uppercase Crockford characters)."
  @spec valid?(term()) :: boolean()
  def valid?(value), do: is_binary(value) and Regex.match?(@pattern, value)

  defp encode(integer, length) do
    for shift <- (length - 1)..0//-1, into: "" do
      binary_part(@alphabet, integer >>> (5 * shift) &&& 31, 1)
    end
  end
end
