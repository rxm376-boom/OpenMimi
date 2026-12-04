defmodule Autogenesis.Money do
  @moduledoc """
  One money formatter, for every surface that shows a number that is money.

  It exists because the platform started needing it in three places at once —
  the share card's cost line, the outcome of a fundraiser, and the pulse on the
  home rail — and the alternative was three copies of a symbol table, which is
  the shape of drift this codebase has removed twice already (two weather paths,
  four once-only mechanisms).

  THE RULE THAT MATTERS IS THE MISSING CASE. With no declared currency this
  formats the number and stops: "1,240", never "$1,240". A guessed symbol is not
  a smaller error than no symbol — it is a WRONG FACT on a page a stranger
  reads, and on a fundraiser it is a wrong fact about money. The one exception
  is a caller that has always defaulted (the per-head cost line, which shipped
  that way): it passes its own default in.
  """

  @symbols %{
    "USD" => "$",
    "EUR" => "€",
    "GBP" => "£",
    "CAD" => "CA$",
    "AUD" => "A$",
    "MXN" => "MX$",
    "NZD" => "NZ$",
    "JPY" => "¥",
    "INR" => "₹",
    "BRL" => "R$",
    "CHF" => "CHF ",
    "SEK" => "kr ",
    "NOK" => "kr ",
    "DKK" => "kr ",
    "PLN" => "zł ",
    "ZAR" => "R"
  }

  @doc "The symbol for an ISO-4217 code, or nil when there is no short form."
  def symbol(code) when is_binary(code), do: Map.get(@symbols, String.upcase(String.trim(code)))
  def symbol(_), do: nil

  @doc """
  Format a number as money in `currency`: `"£1,240"`, `"1,240 CZK"`, or plain
  `"1,240"` when no currency is known.

  Whole numbers stay whole — a goal of £2,000 is not "£2,000.00" — and anything
  with a fractional part keeps two places. Thousands are grouped, because the
  number this draws most often is the one somebody is deciding whether to give
  money to.
  """
  def format(n, currency \\ nil)

  def format(n, currency) when is_integer(n) or is_float(n) do
    # The sign goes OUTSIDE the symbol ("-£45", never "£-45"), which is the only
    # place a naive implementation of this reads as broken.
    sign = if n < 0, do: "-", else: ""
    body = group(abs(n))

    case code(currency) do
      nil -> sign <> body
      c -> if s = symbol(c), do: sign <> s <> body, else: sign <> body <> " " <> c
    end
  end

  def format(_, _), do: nil

  @doc "Group a number's thousands: 1240 -> \"1,240\". Not currency-aware."
  def group(n) when is_integer(n), do: group_digits(Integer.to_string(abs(n)), n < 0)

  def group(n) when is_float(n) do
    if n == trunc(n) do
      group(trunc(n))
    else
      [whole, frac] = :erlang.float_to_binary(abs(n) * 1.0, decimals: 2) |> String.split(".")
      group_digits(whole, n < 0) <> "." <> frac
    end
  end

  def group(other), do: to_string(other)

  defp group_digits(digits, negative?) do
    grouped =
      digits
      |> String.graphemes()
      |> Enum.reverse()
      |> Enum.chunk_every(3)
      |> Enum.map(&Enum.join/1)
      |> Enum.join(",")
      |> String.reverse()

    if negative?, do: "-" <> grouped, else: grouped
  end

  defp code(c) when is_binary(c) do
    case c |> String.trim() |> String.upcase() do
      "" -> nil
      up -> up
    end
  end

  defp code(_), do: nil
end
