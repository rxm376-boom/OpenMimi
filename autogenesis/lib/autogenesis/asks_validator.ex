defmodule Autogenesis.AsksValidator do
  @moduledoc """
  Gate for the `Rsvp`'s `asks` declaration (ASKS-PLAN §1).

  `Asks.normalize_questions/1` is deliberately TOTAL — it drops what it can't
  use so a half-written declaration degrades to fewer questions rather than a
  broken card. That is right at runtime and wrong at build time: a question
  silently dropped is a question the host thinks they are asking and nobody is
  answering. This is where it gets reported instead.

  Everything here is checked against the same rules the normalizer applies, so
  a declaration that passes this validator survives normalization intact —
  which is the property worth having: **what you declared is what gets asked.**
  """

  alias Autogenesis.Asks

  @key_re ~r/^[a-z][a-z0-9_]{0,31}$/

  def validate(%{} = ast) do
    case ast |> Autogenesis.AstRoots.roots() |> collect_rsvps() do
      [] -> :ok
      nodes -> nodes |> Enum.flat_map(&check_node/1) |> result()
    end
  rescue
    _ -> :ok
  end

  def validate(_), do: :ok

  defp result([]), do: :ok
  defp result(errors), do: {:error, errors}

  defp check_node(node) do
    target_check(node) ++ asks_check(node)
  end

  # THE OTHER PROPS A PER-SESSION RSVP MAY NOT CARRY. This lives beside the
  # `asks` session rule because it is the same rule: a "for"-scoped Rsvp is
  # attendance at ONE occurrence, and every *_target prop mirrors an
  # EVENT-level number. `Rsvps.collect_targets/1` and its three siblings used
  # to take these off any node typed Rsvp with no "for" check, and
  # `mirror_headcount/2` writes `counts(list(build.id))` — where `list/1`
  # filters `item_key == ""`, i.e. the event's own rows. So six per-stop
  # targets all received the same event-level number, silently. The collectors
  # now skip them; this is where the builder gets told, rather than watching a
  # declared key never move.
  @session_targets ~w(headcount_target needs_target transport_target mode_target asks_target)

  defp target_check(%{"for" => f} = node) when is_binary(f) and f != "" do
    for prop <- @session_targets, is_binary(Map.get(node, prop)), Map.get(node, prop) != "" do
      ~s|Rsvp "#{prop}" is declared on a per-session Rsvp ("for": "#{f}"). | <>
        ~s|Every *_target mirrors the EVENT's own number, not this session's — | <>
        ~s|move it to the event's Rsvp block. A session's own counts are the | <>
        ~s|component's to draw, not the page's to hold.|
    end
  end

  # AND THE INVERSE, which is the same rule read the other way: `sessions_target`
  # is the ONE target a per-session Rsvp owns (the platform mirrors that
  # session's counts into it, as a joinable list). Declared on the EVENT's
  # block it names a number that block cannot produce, so the page would be
  # left watching a dead key — the exact symptom the rule above exists to stop.
  defp target_check(%{"type" => "Rsvp"} = node) do
    case Map.get(node, "sessions_target") do
      t when is_binary(t) and t != "" ->
        [
          ~s|Rsvp "sessions_target" is declared on the EVENT's Rsvp block. | <>
            ~s|It mirrors the counts of ONE session, so it belongs on the | <>
            ~s|per-session Rsvp — the block inside the row, with "for". The | <>
            ~s|event's own headcount is "headcount_target".|
        ]

      _ ->
        []
    end
  end

  defp target_check(_), do: []

  defp asks_check(node) do
    case Map.get(node, "asks") do
      nil ->
        []

      asks when is_list(asks) ->
        session_check(node) ++ length_check(asks) ++ question_checks(asks)

      other ->
        [
          ~s|Rsvp "asks": must be a LIST of questions like | <>
            ~s|[{"key":"shirt_size","label":"Shirt size","kind":"choice","options":["S","M","L"]}], | <>
            ~s|got #{inspect(other)}|
        ]
    end
  end

  # A per-session Rsvp ("for") is attendance at one occurrence. Questions are
  # about the EVENT and are stored once per guest, so asking them on a session
  # row would store an answer nothing reads back.
  defp session_check(%{"for" => f}) when is_binary(f) and f != "" do
    [
      ~s|Rsvp "asks" is declared on a per-session Rsvp ("for": "#{f}"). | <>
        ~s|Questions are asked once about the event — move "asks" to the event's own Rsvp block.|
    ]
  end

  defp session_check(_), do: []

  defp length_check(asks) do
    max = Asks.max_questions()

    if length(asks) > max do
      [
        ~s|Rsvp "asks": #{length(asks)} questions declared and the ceiling is #{max}. | <>
          ~s|Past that the RSVP card is a survey and people stop finishing it — cut it down, | <>
          ~s|or move the long tail onto the page as its own form.|
      ]
    else
      []
    end
  end

  defp question_checks(asks) do
    {errors, _seen} =
      asks
      |> Enum.with_index()
      |> Enum.reduce({[], MapSet.new()}, fn {q, i}, {errs, seen} ->
        {new, seen} = check_one(q, i, seen)
        {errs ++ new, seen}
      end)

    errors
  end

  defp check_one(q, i, seen) when is_map(q) do
    key = q["key"]
    at = at(key, i)

    cond do
      not is_binary(key) or String.trim(to_string(key)) == "" ->
        {[~s|Rsvp "asks"#{at}: every question needs a "key" — the short snake_case name its answer is stored under.|], seen}

      not Regex.match?(@key_re, key) ->
        {[
           ~s|Rsvp "asks"#{at}: "#{key}" is not a usable key. Use snake_case, starting with a letter | <>
             ~s|(a-z, 0-9 and _, up to 32 characters) — "shirt_size", not "Shirt Size".|
         ], seen}

      key in Asks.reserved_keys() ->
        {[
           ~s|Rsvp "asks"#{at}: "#{key}" is a reserved answer key — the RSVP payload already uses it. Rename the question.|
         ], seen}

      MapSet.member?(seen, key) ->
        {[~s|Rsvp "asks"#{at}: "#{key}" is declared twice. One key, one question — the second answer would overwrite the first.|], seen}

      true ->
        {shape_checks(q, at), MapSet.put(seen, key)}
    end
  end

  defp check_one(other, i, seen),
    do: {[~s|Rsvp "asks"[#{i}]: each question is a map, got #{inspect(other)}|], seen}

  defp shape_checks(q, at) do
    kind_errors(q, at) ++ options_errors(q, at) ++ max_errors(q, at) ++ hidden_errors(q, at) ++
      tally_errors(q, at) ++ host_set_errors(q, at)
  end

  defp kind_errors(%{"kind" => k}, at) when is_binary(k) do
    if k in Asks.kinds() do
      []
    else
      [
        ~s|Rsvp "asks"#{at}: "kind" is one of #{Enum.join(Asks.kinds(), " | ")}, got "#{k}". | <>
          ~s|Each kind exists because the platform can tally it: choice and yes_no count, number totals, text lists.|
      ]
    end
  end

  defp kind_errors(%{"kind" => k}, at) when not is_nil(k),
    do: [~s|Rsvp "asks"#{at}: "kind" must be a string, got #{inspect(k)}|]

  # No kind is legal — it reads as free text, the least surprising default.
  defp kind_errors(_, _), do: []

  defp options_errors(%{"kind" => "choice"} = q, at) do
    case q["options"] do
      list when is_list(list) ->
        clean = list |> Enum.filter(&(is_binary(&1) and String.trim(&1) != "")) |> Enum.uniq()

        cond do
          length(clean) < 2 ->
            [
              ~s|Rsvp "asks"#{at}: a "choice" question needs at least two distinct non-empty "options" | <>
                ~s|(it has #{length(clean)}). One option is not a question; use "yes_no" if it is a yes-or-no.|
            ]

          length(clean) != length(list) ->
            [~s|Rsvp "asks"#{at}: "options" has blank or duplicate entries — every option must be a distinct non-empty string.|]

          true ->
            []
        end

      nil ->
        [~s|Rsvp "asks"#{at}: a "choice" question needs "options" — the list of answers to choose between.|]

      other ->
        [~s|Rsvp "asks"#{at}: "options" must be a list of strings, got #{inspect(other)}|]
    end
  end

  defp options_errors(q, at) do
    if is_list(q["options"]) and q["options"] != [] and q["kind"] not in [nil, "choice"] do
      [~s|Rsvp "asks"#{at}: "options" only means something on a "choice" question — this one is "#{q["kind"]}".|]
    else
      []
    end
  end

  defp max_errors(%{"kind" => "number"} = q, at) do
    host? = q["answered_by"] == "host"

    case q["max"] do
      nil -> []
      n when is_integer(n) and n >= 1 and n <= 99 -> []
      # A number the host gives out (a race number) runs higher.
      n when is_integer(n) and n >= 1 and n <= 99_999 and host? -> []
      other -> [~s|Rsvp "asks"#{at}: "max" is a whole number from 1 to #{if q["answered_by"] == "host", do: 99_999, else: Asks.number_max()}, got #{inspect(other)}|]
    end
  end

  defp max_errors(_, _), do: []

  # A required question nobody is shown can never be answered, and `ready`
  # would wait on it forever.
  defp hidden_errors(%{"hidden" => true, "required" => true}, at),
    do: [~s|Rsvp "asks"#{at}: a question cannot be both "hidden" and "required" — nobody is asked it, so it can never be answered.|]

  defp hidden_errors(_, _), do: []

  # WHO ANSWERS (owner, Sep 30 2026). A host-set question is never put to the
  # guest, so "required" would hold their Going step on something they cannot
  # answer; "private" only means something on a host-set one.
  defp host_set_errors(q, at) do
    by = q["answered_by"]

    cond do
      not is_nil(by) and by not in ["guest", "host"] ->
        [~s|Rsvp "asks"#{at}: "answered_by" is "guest" (the default) or "host", got #{inspect(by)}.|]

      by == "host" and q["required"] == true ->
        [~s|Rsvp "asks"#{at}: a question the host answers cannot be "required" — the guest is never asked it.|]

      q["private"] == true and by != "host" ->
        [~s|Rsvp "asks"#{at}: "private" only means something with "answered_by": "host" — a guest always sees what they answered themselves.|]

      # WALKS-37-40-PLAN §2: every person in the party answers it – the
      # guest's own question, never one the host fills in per member.
      not is_nil(q["each"]) and not is_boolean(q["each"]) ->
        [~s|Rsvp "asks"#{at}: "each" is true or false, got #{inspect(q["each"])}.|]

      q["each"] == true and by == "host" ->
        [~s|Rsvp "asks"#{at}: "each" asks every person a guest brings, so it cannot go with "answered_by": "host" — the host answers per guest, once.|]

      true ->
        []
    end
  end

  # `show_tally` on free text is dropped by normalization, and a declaration
  # that is silently dropped is exactly the shape this suite exists to catch.
  defp tally_errors(%{"show_tally" => true} = q, at) do
    if to_string(q["kind"]) in Autogenesis.Asks.tallyable_kinds() do
      []
    else
      [
        ~s|Rsvp "asks"#{at}: "show_tally" needs a question the platform can count — choice, yes_no or number. Free text answers are not an aggregate, and publishing them would be publishing the answers.|
      ]
    end
  end

  defp tally_errors(_, _), do: []

  defp at(key, _i) when is_binary(key), do: ~s| "#{key}"|
  defp at(_, i), do: "[#{i}]"

  defp collect_rsvps(roots), do: Enum.flat_map(List.wrap(roots), &walk/1)

  defp walk(node) when is_map(node) do
    self = if node["type"] == "Rsvp", do: [node], else: []
    self ++ Enum.flat_map(Map.values(node), &walk/1)
  end

  defp walk(list) when is_list(list), do: Enum.flat_map(list, &walk/1)
  defp walk(_), do: []
end
