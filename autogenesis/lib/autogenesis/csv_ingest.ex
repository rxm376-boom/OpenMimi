defmodule Autogenesis.CsvIngest do
  @moduledoc """
  Parse an uploaded CSV/TSV into collection-ready records plus a compact
  profile the build LLM can design against.

  Security posture: cells are DATA, never instructions or formulas —
  values are stored as plain strings/numbers/bools. Leading formula sigils
  (= + - @) are neutralized with a leading apostrophe ONLY when the cell is
  non-numeric (classic CSV-formula-injection guard for any future export),
  control characters are stripped, and hard caps bound rows, columns, and
  cell sizes.

  Output:

      {:ok, %{
        headers: ["region", "revenue", ...],          # sanitized, deduped
        rows: [%{"id" => uuid, "region" => "East", "revenue" => 1200.5}, ...],
        profile: %{
          row_count: 412,
          truncated: false,
          columns: [%{name, type, examples: [..up to 3..]}]
        }
      }}
  """

  @max_rows 1_000
  @max_cols 40
  @max_cell_len 500

  def parse(bytes) when is_binary(bytes) do
    text = Autogenesis.Uploads.to_utf8(bytes)

    lines = split_lines(text)

    case lines do
      [] ->
        {:error, "the file is empty"}

      [header_line | rest] ->
        delim = detect_delimiter(header_line)
        raw_headers = parse_line(header_line, delim)

        if raw_headers == [] or Enum.all?(raw_headers, &(&1 == "")) do
          {:error, "the file has no header row"}
        else
          headers = sanitize_headers(raw_headers) |> Enum.take(@max_cols)

          truncated = length(rest) > @max_rows

          rows =
            rest
            |> Enum.take(@max_rows)
            |> Enum.map(&parse_line(&1, delim))
            |> Enum.reject(fn cells -> Enum.all?(cells, &(&1 == "")) end)
            |> Enum.map(&row_to_record(&1, headers))

          if rows == [] do
            {:error, "the file has a header but no data rows"}
          else
            {:ok,
             %{
               headers: headers,
               rows: rows,
               profile: %{
                 row_count: length(rows),
                 truncated: truncated,
                 columns: profile_columns(headers, rows)
               }
             }}
          end
        end
    end
  end

  # ====================================================================
  # CONTACTS (INVITE-IMPORT §1)
  # ====================================================================

  @email_headers ~w(email e-mail email_address emailaddress mail address contact)
  @name_headers ~w(name full_name fullname first_name firstname guest person who)

  @doc """
  Read a guest list out of an uploaded CSV: `{:ok, %{contacts:, invalid:,
  rows:, truncated:}}` where each contact is `%{email:, name:}`.

  DELIBERATELY NOT `parse/1`. That one is built for a DATASET the builder
  designs a page around — it consumes row 1 as headers unconditionally,
  synthesizes an id per row and profiles the columns. A guest list is a
  different document: it very often has NO header at all (a column of
  addresses pasted out of a mail client), and consuming row 1 there silently
  drops the first person on the list — the one failure nobody would ever
  notice, because the file still imports and still reports a number.

  So the header is DETECTED rather than assumed: a first row containing
  something that parses as an email address is data.

  Every cell of every row is scanned for the address, which means a file with
  the email in the fourth column works with no mapping UI at all. A NAME is
  taken only where the platform can be confident of one — a column the header
  names, or the single other cell of a two-column row that looks like a name
  rather than a number. Anything else is left blank and derived from the
  address downstream, because a wrong name on somebody's invitation is worse
  than none.

  Rows with no address at all are returned in `invalid` so the host is told
  what did not make it, rather than quietly getting a smaller number back.
  """
  def contacts(bytes) when is_binary(bytes) do
    text = Autogenesis.Uploads.to_utf8(bytes)

    case split_lines(text) do
      [] ->
        {:error, "the file is empty"}

      [first | _] = lines ->
        delim = detect_delimiter(first)
        rows = Enum.map(lines, &parse_line(&1, delim))
        {headers, body} = split_header(rows)

        truncated = length(body) > @max_rows
        body = Enum.take(body, @max_rows)

        email_col = column_for(headers, @email_headers)
        name_col = column_for(headers, @name_headers)

        {found, invalid} =
          body
          |> Enum.reject(fn cells -> Enum.all?(cells, &(&1 == "")) end)
          |> Enum.reduce({[], []}, fn cells, {ok, bad} ->
            case email_in(cells, email_col) do
              nil ->
                {ok, [cells |> Enum.reject(&(&1 == "")) |> Enum.join(" ") |> String.slice(0, 80) | bad]}

              email ->
                {[%{email: email, name: name_in(cells, name_col, email)} | ok], bad}
            end
          end)

        case Enum.reverse(found) do
          [] -> {:error, "no email addresses in that file"}
          list -> {:ok, %{contacts: list, invalid: Enum.reverse(invalid), rows: length(body), truncated: truncated}}
        end
    end
  rescue
    _ -> {:error, "that file could not be read"}
  end

  def contacts(_), do: {:error, "that file could not be read"}

  # A first row carrying an address IS the first guest. Only a row with no
  # address anywhere is read as a header.
  defp split_header([first | rest] = all) do
    if Enum.any?(first, &email?/1) do
      {[], all}
    else
      {sanitize_headers(first), rest}
    end
  end

  defp split_header([]), do: {[], []}

  defp column_for([], _names), do: nil

  defp column_for(headers, names) do
    Enum.find_index(headers, fn h ->
      h = h |> to_string() |> String.downcase() |> String.replace(~r/[^a-z_]/, "")
      h in names
    end)
  end

  # The named column first, then any cell that is an address — so a file with
  # no header, or a header this does not recognise, still imports.
  defp email_in(cells, col) do
    named = col && Enum.at(cells, col)

    cond do
      email?(named) -> normalize_email(named)
      true -> cells |> Enum.find(&email?/1) |> normalize_email()
    end
  end

  defp name_in(cells, col, email) do
    named = col && Enum.at(cells, col)

    cond do
      is_binary(named) and String.trim(named) != "" ->
        String.slice(String.trim(named), 0, 80)

      # A two-column row with no header: the other cell is a name only if it
      # reads like one. A phone number or an id column must not become
      # somebody's name on their own invitation.
      true ->
        case Enum.reject(cells, &(&1 == "" or normalize_email(&1) == email)) do
          [only] -> if name_shaped?(only), do: String.slice(String.trim(only), 0, 80), else: nil
          _ -> nil
        end
    end
  end

  defp name_shaped?(s) when is_binary(s) do
    t = String.trim(s)
    t != "" and String.length(t) <= 80 and not String.contains?(t, "@") and
      not Regex.match?(~r/\d/, t)
  end

  defp name_shaped?(_), do: false

  @doc """
  True for something that will survive the participant changeset's own format
  check. Deliberately the same shape rather than a cleverer one: an address
  this accepts and the changeset then rejects would import as a silent skip.
  """
  def email?(s) when is_binary(s), do: Regex.match?(~r/^[^\s@,;]+@[^\s@,;]+\.[^\s@,;]{2,}$/, String.trim(s))
  def email?(_), do: false

  defp normalize_email(s) when is_binary(s), do: s |> String.trim() |> String.downcase()
  defp normalize_email(_), do: nil

  # ====================================================================
  # LINE / FIELD PARSING (RFC-4180-ish: quoted fields, embedded delimiters
  # and quotes; embedded newlines in quotes are handled by the re-join pass)
  # ====================================================================

  defp split_lines(text) do
    # First split on newlines, then re-join lines that are inside an open
    # quote (odd number of unescaped quotes so far).
    text
    |> String.split(~r/\r\n|\n|\r/)
    |> Enum.reduce([], fn line, acc ->
      case acc do
        [prev | rest] ->
          if open_quote?(prev) do
            [prev <> "\n" <> line | rest]
          else
            [line | acc]
          end

        [] ->
          [line]
      end
    end)
    |> Enum.reverse()
    |> Enum.reject(&(String.trim(&1) == ""))
  end

  defp open_quote?(line) do
    line |> String.graphemes() |> Enum.count(&(&1 == "\"")) |> rem(2) == 1
  end

  defp detect_delimiter(header_line) do
    [{",", count(header_line, ",")}, {";", count(header_line, ";")}, {"\t", count(header_line, "\t")}]
    |> Enum.max_by(fn {_d, c} -> c end)
    |> case do
      {_d, 0} -> ","
      {d, _} -> d
    end
  end

  defp count(s, sub), do: s |> String.split(sub) |> length() |> Kernel.-(1)

  # Single-line field parser with quote handling.
  defp parse_line(line, delim) do
    parse_chars(String.graphemes(line), delim, false, "", [])
    |> Enum.map(&clean_cell/1)
  end

  defp parse_chars([], _delim, _in_q, field, acc), do: Enum.reverse([field | acc])

  defp parse_chars(["\"", "\"" | rest], delim, true, field, acc),
    do: parse_chars(rest, delim, true, field <> "\"", acc)

  defp parse_chars(["\"" | rest], delim, in_q, field, acc),
    do: parse_chars(rest, delim, not in_q, field, acc)

  defp parse_chars([c | rest], delim, false, field, acc) when c == delim,
    do: parse_chars(rest, delim, false, "", [field | acc])

  defp parse_chars([c | rest], delim, in_q, field, acc),
    do: parse_chars(rest, delim, in_q, field <> c, acc)

  defp clean_cell(cell) do
    cell
    |> String.replace(~r/[\x00-\x08\x0B\x0C\x0E-\x1F]/u, "")
    |> String.trim()
    |> String.slice(0, @max_cell_len)
  end

  # ====================================================================
  # HEADERS / RECORDS / TYPES
  # ====================================================================

  defp sanitize_headers(raw) do
    raw
    |> Enum.with_index()
    |> Enum.map(fn {h, i} ->
      base =
        h
        |> String.downcase()
        |> String.replace(~r/[^a-z0-9]+/, "_")
        |> String.trim("_")

      base = if base == "", do: "col_#{i + 1}", else: base
      if base =~ ~r/^\d/, do: "c_" <> base, else: base
    end)
    |> dedupe_headers()
  end

  defp dedupe_headers(headers) do
    headers
    |> Enum.reduce({[], %{}}, fn h, {out, seen} ->
      n = Map.get(seen, h, 0)
      name = if n == 0, do: h, else: "#{h}_#{n + 1}"
      {[name | out], Map.put(seen, h, n + 1)}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp row_to_record(cells, headers) do
    headers
    |> Enum.with_index()
    |> Map.new(fn {h, i} -> {h, coerce(Enum.at(cells, i, ""))} end)
    |> Map.put("id", Ecto.UUID.generate())
  end

  # Type coercion: number, bool, else (formula-guarded) string.
  defp coerce(cell) do
    cond do
      cell == "" ->
        ""

      cell =~ ~r/^-?\d+$/ ->
        String.to_integer(cell)

      cell =~ ~r/^-?\d*\.\d+$/ ->
        String.to_float(if String.starts_with?(cell, "."), do: "0" <> cell, else: cell)

      String.downcase(cell) in ["true", "false"] ->
        String.downcase(cell) == "true"

      String.first(cell) in ["=", "+", "@", "-"] ->
        # Formula-injection guard for any future spreadsheet export. Numeric
        # cells were already coerced above, so a remaining leading "-" is text.
        "'" <> cell

      true ->
        cell
    end
  end

  defp profile_columns(headers, rows) do
    Enum.map(headers, fn h ->
      values = rows |> Enum.map(&Map.get(&1, h)) |> Enum.reject(&(&1 == "" or is_nil(&1)))

      type =
        cond do
          values == [] -> "empty"
          Enum.all?(values, &is_number/1) -> "number"
          Enum.all?(values, &is_boolean/1) -> "boolean"
          Enum.all?(values, &date_like?/1) -> "date"
          true -> "string"
        end

      %{
        "name" => h,
        "type" => type,
        "examples" => values |> Enum.take(3) |> Enum.map(&to_string/1)
      }
    end)
  end

  defp date_like?(v) when is_binary(v),
    do: v =~ ~r/^\d{4}-\d{2}-\d{2}/ or v =~ ~r/^\d{1,2}\/\d{1,2}\/\d{2,4}$/

  defp date_like?(_), do: false
end
