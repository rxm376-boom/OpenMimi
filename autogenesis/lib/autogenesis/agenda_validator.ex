defmodule Autogenesis.AgendaValidator do
  @moduledoc """
  Checks the optional top-level `"agenda"` pointer — the page's declared
  schedule, read by the platform for the d0 push, the manager's brief and
  the `.ics` (see `Autogenesis.Agenda` for the contract).

  WHY. The pointer is consumed OUTSIDE the page (a push body, a calendar
  file, the assistant's facts), where a wrong field name has no error
  boundary — the push just says "is today" and the calendar carries no
  days, and nothing looks broken. So the shape is checked at build time
  against the tree: the source must be a real list the page owns, and the
  fields must exist in its schema when one is declared.

  Checks (base tree only, like `PulseValidator`):

    * `"agenda"` is a map with a non-empty string `source`;
    * `source` is a BARE name — a seeded state key, a derived key, or a
      collection/schema name — never a `$state.` binding;
    * `at` / `title` / `detail`, when given, are non-empty strings;
    * `day_starts_at`, when given, is an hour 0-12 (the night-of boundary);
    * when `schemas[source]` declares fields, `at` and `title` (and
      `detail` when given) name fields it has.
  """

  def validate(%{} = ast) do
    case Map.get(ast, "agenda") do
      nil -> :ok
      %{} = a -> check(a, ast)
      other -> {:error, [~s(agenda: must be a map like {"source":"blocks","at":"at","title":"title"}, got #{inspect(other)})]}
    end
  end

  def validate(_), do: :ok

  defp check(a, ast) do
    source = a["source"]

    errors =
      cond do
        not is_binary(source) or String.trim(source) == "" ->
          [~s|agenda: "source" is required — the bare name of the list the schedule lives in|]

        String.starts_with?(source, "$") ->
          [~s|agenda: "source" is a BARE key ("blocks"), not a binding ("#{source}") — same rule as a derived key's source|]

        source not in known_lists(ast) ->
          [~s|agenda: "source" "#{source}" is not a seeded state key, derived key or collection on this page|]

        true ->
          []
      end

    # An out-of-range boundary degrades to 0 in Agenda.spec/1, which is the
    # safe direction, and silent: the page would look exactly like one that
    # never declared it, so a "day_starts_at": 24 is reported here instead.
    boundary_errors =
      case Map.fetch(a, "day_starts_at") do
        :error ->
          []

        {:ok, h} when is_integer(h) and h >= 0 and h <= 12 ->
          []

        {:ok, h} ->
          [
            ~s|agenda: "day_starts_at" is the hour a day begins for this | <>
              ~s|schedule — an integer 0-12, where 4 files everything before | <>
              ~s|04:00 under the night before. Got #{inspect(h)}.|
          ]
      end

    field_errors =
      ~w(at title detail)
      |> Enum.flat_map(fn k ->
        case Map.fetch(a, k) do
          :error -> []
          {:ok, v} when is_binary(v) and v != "" -> []
          {:ok, v} -> [~s|agenda: "#{k}" must be a non-empty field name, got #{inspect(v)}|]
        end
      end)

    schema_errors =
      if errors == [] and field_errors == [] do
        spec = Autogenesis.Agenda.spec(%{"agenda" => a}) || %{}

        case schema_fields(ast, source) do
          nil ->
            []

          fields ->
            [{"at", spec[:at]}, {"title", spec[:title]}, {"detail", spec[:detail]}]
            |> Enum.reject(fn {_, f} -> is_nil(f) end)
            |> Enum.flat_map(fn {k, f} ->
              if f in fields,
                do: [],
                else: [~s|agenda: "#{k}" names field "#{f}" but the "#{source}" schema has #{inspect(fields)}|]
            end)
        end
      else
        []
      end

    case errors ++ boundary_errors ++ field_errors ++ schema_errors do
      [] -> :ok
      errs -> {:error, errs}
    end
  end

  defp known_lists(ast) do
    map_keys(ast, "state") ++ map_keys(ast, "derived_keys") ++ map_keys(ast, "collections") ++ map_keys(ast, "schemas")
  end

  defp schema_fields(ast, source) do
    case get_in(ast, ["schemas", source, "fields"]) do
      %{} = f -> Map.keys(f)
      _ -> nil
    end
  end

  defp map_keys(ast, key) do
    case Map.get(ast, key) do
      %{} = m -> Map.keys(m)
      _ -> []
    end
  end
end
