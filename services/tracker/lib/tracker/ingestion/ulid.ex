defmodule Tracker.Ingestion.Ulid do
  @moduledoc """
  ULID: 26 Crockford base32 characters, a 48-bit millisecond time followed by 80
  random bits, so ids sort by time. Used for events that arrive without an id.
  """

  import Bitwise

  # Crockford base32: no I, L, O or U, so ids are hard to misread.
  @alphabet "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

  # \A and \z, not ^ and $: $ also matches before a final newline.
  @pattern ~r/\A[0-9A-HJKMNP-TV-Z]{26}\z/

  @doc "A new ULID for the current time."
  @spec generate() :: String.t()
  def generate, do: generate_for_time(System.system_time(:millisecond))

  @doc "A new ULID whose time part is `time_ms`, in milliseconds since the epoch."
  @spec generate_for_time(non_neg_integer()) :: String.t()
  def generate_for_time(time_ms) do
    <<random::80>> = :crypto.strong_rand_bytes(10)
    encode_base32(time_ms, 10) <> encode_base32(random, 16)
  end

  @doc "Whether `value` is a well-formed ULID (26 uppercase Crockford characters)."
  @spec well_formed?(term()) :: boolean()
  def well_formed?(value), do: is_binary(value) and Regex.match?(@pattern, value)

  defp encode_base32(integer, length) do
    for shift <- (length - 1)..0//-1, into: "" do
      binary_part(@alphabet, integer >>> (5 * shift) &&& 31, 1)
    end
  end
end
