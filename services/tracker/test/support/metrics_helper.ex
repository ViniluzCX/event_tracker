defmodule Tracker.MetricsHelper do
  @moduledoc """
  Reads one value out of the Prometheus text. The metrics are global to the VM, so tests
  compare a value before and after instead of expecting an absolute number.
  """

  @doc "The value of `name` with exactly these labels, or 0 when it has none yet."
  def value(name, labels \\ %{}) do
    wanted = labels |> Enum.map(fn {k, v} -> ~s(#{k}="#{v}") end) |> Enum.sort()

    Tracker.Metrics.scrape()
    |> String.split("\n", trim: true)
    |> Enum.find_value(0, fn line -> line_value(line, name, wanted) end)
  end

  defp line_value("#" <> _comment, _name, _wanted), do: nil

  defp line_value(line, name, wanted) do
    case Regex.run(~r/\A#{Regex.escape(name)}(?:\{(.*)\})? (\S+)\z/, line) do
      [_, label_text, number] ->
        if labels_of(label_text) == wanted,
          do: parse(number)

      [_, number] ->
        if wanted == [],
          do: parse(number)

      _no_match ->
        nil
    end
  end

  defp labels_of(""), do: []
  defp labels_of(text), do: text |> String.split(~r/,(?=\w+=")/) |> Enum.sort()

  defp parse(number) do
    case Float.parse(number) do
      {value, _rest} ->
        value

      :error ->
        0
    end
  end
end
