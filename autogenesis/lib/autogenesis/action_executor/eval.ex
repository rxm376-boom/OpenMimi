defmodule Autogenesis.ActionExecutor.Eval do
  @moduledoc """
  Row identity, condition evaluation, modulo-aware arithmetic, deep map traversal and aggregation/filter helpers.

  Split out of `Autogenesis.ActionExecutor` (CLEANUP-PLAN, section 7). The
  action vocabulary itself — every `do_execute/4` clause, in order — stays there.
  """


  # ====================================================================
  # ROW IDENTITY — one predicate for every collection op.
  # ====================================================================
  #
  #   "match_key": "id", "match_value": "$action_payload.id"   # single field
  #   "match": {"run_id": "$action_payload.id",
  #             "user_id": "$context.caller_id"}               # COMPOUND
  #
  # COMPOUND identity is what per-(person, THING) rows need: one RSVP per
  # runner per run, one score per judge per entry, one claim per member per
  # shift. It is an extremely common app shape and, until this clause existed,
  # there was no way to SAY it. The workaround the corpus grew was to
  # format_string a composite ("<run_id>-<caller_id>") into a $local scratch key
  # and match on THAT — which puts a durable row's IDENTITY into per-client
  # draft state. When the scratch key was stale, never written, or cleared by an
  # unrelated form reset, the upsert matched nothing and silently inserted a
  # DUPLICATE, or matched the wrong row; nothing downstream could tell, because
  # "" is a perfectly valid match value. Identity now never leaves the server
  # turn that computes it.
  #
  # Every clause value resolves like any other action value ($context.caller_id,
  # $action_payload.*, $state.*, $local.*, or a literal), and a clause whose
  # value is a LIST matches any member, exactly like match_value does.
  #
  # An absent or empty "match" falls through to match_key/match_value, so
  # nothing about existing actions changes.
  def row_matcher(action, state) do
    case Map.get(action, "match") do
      m when is_map(m) and map_size(m) > 0 ->
        pairs =
          Enum.map(m, fn {field, src} ->
            {field, Autogenesis.ActionExecutor.Values.resolve_action_value(src, state, action["payload"])}
          end)

        fn r ->
          is_map(r) and
            Enum.all?(pairs, fn {f, v} -> Autogenesis.ActionExecutor.Dates.match_value?(Map.get(r, f), v) end)
        end

      _ ->
        key = action["match_key"] || "id"
        resolved = Autogenesis.ActionExecutor.Values.resolve_action_value(action["match_value"], state, action["payload"])
        fn r -> is_map(r) and Autogenesis.ActionExecutor.Dates.match_value?(Map.get(r, key), resolved) end
    end
  end

  # The record a compound upsert INSERTS must carry the fields it matched on,
  # or the NEXT upsert cannot find it and every write inserts a fresh row. The
  # author's value_source normally spells them out — this backfills the ones it
  # forgot, reusing the values already resolved for the match so the two can
  # never disagree. put_new, so an explicit value_source always wins; a clause
  # that resolved to nothing is skipped rather than stamped blank.
  def seed_match_fields(record, action, state) when is_map(record) do
    case Map.get(action, "match") do
      m when is_map(m) and map_size(m) > 0 ->
        Enum.reduce(m, record, fn {field, src}, acc ->
          case Autogenesis.ActionExecutor.Values.resolve_action_value(src, state, action["payload"]) do
            nil -> acc
            "" -> acc
            v -> Map.put_new(acc, field, v)
          end
        end)

      _ ->
        record
    end
  end

  def seed_match_fields(record, _action, _state), do: record

  # Aggregate a non-empty list of numbers under a named op. Shared by
  # array_group_agg and array_time_bucket.
  def aggregate(_op, []), do: 0
  def aggregate("avg", vs), do: Enum.sum(vs) / length(vs)
  def aggregate("min", vs), do: Enum.min(vs)
  def aggregate("max", vs), do: Enum.max(vs)
  def aggregate("count", vs), do: length(vs)
  def aggregate(_sum, vs), do: Enum.sum(vs)

  # array_compute_field helpers: resolve `b` (a $-binding against live state,
  # a field name, or a numeric literal) and apply the row op.
  def field_or_num("$" <> _ = b, _item, state),
    do: Autogenesis.ActionExecutor.Derivations.parse_number(Autogenesis.ActionExecutor.Values.resolve_action_value(b, state, nil))

  def field_or_num(b, item, _state) when is_binary(b),
    do: if(Map.has_key?(item, b), do: Autogenesis.ActionExecutor.Derivations.parse_number(Map.get(item, b)), else: Autogenesis.ActionExecutor.Derivations.parse_number(b))

  def field_or_num(b, _item, _state) when is_number(b), do: b
  def field_or_num(_b, _item, _state), do: 0

  def row_op("add", a, b), do: a + b
  def row_op("sub", a, b), do: a - b
  def row_op("div", a, b), do: if(b == 0, do: 0, else: a / b)
  def row_op(_mul, a, b), do: a * b

  # Chronologically-sortable bucket label for a datetime. Week uses a simple
  # day-of-year/7 scheme (kept identical on the client) so engines agree.
  def bucket_key(nil, _unit), do: nil
  def bucket_key(%DateTime{} = dt, "month"), do: "#{dt.year}-#{pad2(dt.month)}"

  def bucket_key(%DateTime{} = dt, "week") do
    week = div(Date.day_of_year(DateTime.to_date(dt)) - 1, 7) + 1
    "#{dt.year}-W#{pad2(week)}"
  end

  def bucket_key(%DateTime{} = dt, _day),
    do: Date.to_iso8601(DateTime.to_date(dt))

  defp pad2(n), do: String.pad_leading(to_string(n), 2, "0")

  # ====================================================================
  # CONDITION EVALUATION
  # ====================================================================

  # THE EXPRESSION SUBSTITUTION BOUNDARY.
  #
  # Every string that reaches an evaluator — Abacus.eval in `compute`, and
  # evaluate_condition for `conditional` / schedule `only_if` / trigger `when` /
  # all_of|any_of|none_of — goes through HERE, never through
  # inject_state_into_string.
  #
  # The difference is the formatter. inject_state_into_string splices values in
  # RAW because its consumers are text: a toast, an llm_prompt, format_string.
  # Raw is correct there and wrong here — a state value carrying operator
  # characters (`1)+(9`, `0 or 1`) becomes SYNTAX rather than a value, and
  # ExpressionValidator can't catch it because it only ever sees the template at
  # build time, not the runtime values spliced into it. This function uses
  # format_for_abacus, which emits exactly one grammar-legal token per
  # substitution (bare number | quoted string | "0"), so the shape of the
  # expression is fixed by the AST author and cannot be changed by data.
  #
  # If you add a new expression evaluator, call this. If you add a new text
  # interpolation, call inject_state_into_string.
  def inject_for_expression(expr, state, payload),
    do: Autogenesis.ActionExecutor.inject_state_into_string_for_trigger(expr, state, payload)

  # MODULO ROUTING. Abacus's lexer has no "%" token, but ExpressionValidator's
  # grammar (and the doctrine) admit it — so before this branch existed, a valid
  # "$state.turn % 2 == 0" passed validation and then evaluated to a silent
  # "Error"/false at runtime: works-but-wrong with no signal anywhere. Any
  # expression containing "%" OUTSIDE a quoted string routes to our own
  # evaluator (eval_mod_expr, same closed grammar); everything else keeps the
  # exact classic path. On a parse failure we fall THROUGH to the classic path
  # rather than to truthiness, so a substituted VALUE that merely contains a
  # percent sign ("50%" == "50%") keeps its old behavior bit-for-bit.
  def evaluate_condition(expr) do
    if modulo_candidate?(expr) do
      case eval_mod_expr(expr) do
        {:ok, true} -> true
        {:ok, false} -> false
        {:ok, n} when is_number(n) -> n != 0
        _ -> evaluate_condition_classic(expr)
      end
    else
      evaluate_condition_classic(expr)
    end
  end

  defp evaluate_condition_classic(expr) do
    cond do
      match = Regex.run(~r/^\s*(.+?)\s*==\s*(.+?)\s*$/, expr) ->
        [_, a, b] = match
        strip_quotes(a) == strip_quotes(b)

      match = Regex.run(~r/^\s*(.+?)\s*!=\s*(.+?)\s*$/, expr) ->
        [_, a, b] = match
        strip_quotes(a) != strip_quotes(b)

      # A bare TRUTHINESS check ("condition": "$local.my_weather.timezone")
      # whose substitution left a plain string ("America/New_York", "Athens,
      # Greece"). Don't hand these to Abacus — it parses "America/Phoenix" as a
      # division of undefined variables and prints an "undefined variable"
      # compile diagnostic before erroring. Match the client-side gate
      # semantics (show / visible_when): non-empty is truthy. nil/"" were
      # already substituted to "0" upstream, so absent values stay falsy.
      bare_literal?(expr) ->
        truthy_literal?(expr)

      true ->
        case Abacus.eval(expr) do
          {:ok, true} -> true
          # A successfully-evaluated FALSE is FALSE. This clause was missing:
          # {:ok, false} fell into the unparseable fallback below and read as
          # TRUE — so every Abacus-evaluated comparison ("$state.stock < 10")
          # and &&-chain that was genuinely false answered true. The ==/!=
          # fast paths above masked it for most conditions; row_compute
          # booleans exposed it (build 446: at_target true on a row with no
          # price and no target).
          {:ok, false} -> false
          {:ok, val} when is_number(val) -> val != 0
          # Unparseable leftovers (multi-token strings that slipped the
          # bare-literal test) still degrade to truthiness, not silent false.
          _ -> truthy_literal?(expr)
        end
    end
  end

  # A substituted value rather than an expression: contains a letter, none of
  # the arithmetic/comparison operator characters, and no boolean keywords.
  # "-" and "/" are deliberately NOT operators here — dates ("2026-07-18") and
  # IANA zones ("America/Phoenix") are values; alphabetic "arithmetic" would be
  # undefined variables in Abacus anyway (same truthy outcome, minus the noise).
  defp bare_literal?(expr) do
    String.match?(expr, ~r/[A-Za-z]/) and
      not String.match?(expr, ~r/[+*^<>=()!%]/) and
      not String.match?(expr, ~r/\b(and|or|not)\b/i)
  end

  # Truthiness of a resolved, non-arithmetic condition value. "0" covers the
  # nil/"" substitution from inject_state_into_string.
  defp truthy_literal?(expr) do
    case expr |> strip_quotes() |> String.downcase() do
      "" -> false
      "0" -> false
      "false" -> false
      "null" -> false
      _ -> true
    end
  end

  # Strips a MATCHED pair of quotes — double OR single. Single quotes matter:
  # authors (and the model) write `$x == 'open'` because the client-side
  # `compute` grammar accepts it, and the old double-quote-only strip made the
  # same comparison silently FALSE server-side ('open' != open). Only a
  # matched pair is stripped, so an apostrophe ("don't") is never mangled.
  defp strip_quotes(s) do
    t = String.trim(s)

    cond do
      byte_size(t) >= 2 and String.starts_with?(t, "\"") and String.ends_with?(t, "\"") ->
        String.slice(t, 1..-2//1)

      byte_size(t) >= 2 and String.starts_with?(t, "'") and String.ends_with?(t, "'") ->
        String.slice(t, 1..-2//1)

      true ->
        t
    end
  end

  # ====================================================================
  # MODULO-AWARE ARITHMETIC
  #
  # Abacus's lexer has no "%" token, but ExpressionValidator's closed grammar
  # (numbers, $paths, "+ - * / %", comparisons, parens, quoted strings) has
  # always admitted it — so a validated "$state.turn % 2" reached Abacus.eval,
  # lexed as garbage, and wrote "Error" (compute) or read false (conditional):
  # works-but-wrong with no error at build time. These functions close the gap
  # with our OWN evaluator over exactly the validator's grammar — nothing more
  # (no ^, no !, no booleans) — used only when "%" is present, so every
  # %-free expression keeps Abacus's behavior bit-for-bit.
  #
  # Semantics: floored modulo (Integer.mod), so a negative LHS wraps into
  # [0, rhs) — the answer turn rotation actually wants. Modulo/divide by zero
  # yield 0, matching sanitize_compute_number's "honest nothing-yet" posture.
  # Unary minus is accepted ONLY because format_for_abacus substitutes a
  # negative VALUE as "-5"; the authored grammar still forbids it.
  # ====================================================================

  # Route a pure-arithmetic expression: "%" present -> our evaluator (falling
  # back to Abacus if it can't parse), otherwise straight to Abacus.
  def eval_arithmetic(expr) when is_binary(expr) do
    if modulo_candidate?(expr) do
      case eval_mod_expr(expr) do
        {:ok, v} -> {:ok, v}
        error ->
          case Abacus.eval(expr) do
            {:ok, v} -> {:ok, v}
            _ -> error
          end
      end
    else
      Abacus.eval(expr)
    end
  end

  def eval_arithmetic(expr), do: Abacus.eval(expr)

  defp modulo_candidate?(expr), do: is_binary(expr) and String.contains?(expr, "%")

  defp eval_mod_expr(expr) when is_binary(expr) do
    with {:ok, tokens} <- mod_tokenize(expr, []),
         {:ok, value, []} <- mod_parse_cmp(tokens) do
      {:ok, value}
    else
      {:ok, _value, _trailing} -> {:error, :trailing_tokens}
      {:error, reason} -> {:error, reason}
    end
  end

  defp eval_mod_expr(_), do: {:error, :not_a_string}

  # --- tokenizer (mirror of ExpressionValidator's, with values not $paths:
  # by the time an expression reaches an evaluator every $path has already
  # been substituted by inject_for_expression into one grammar-legal token) ---

  defp mod_tokenize("", acc), do: {:ok, Enum.reverse(acc)}

  defp mod_tokenize(<<c::utf8, rest::binary>>, acc) when c in [?\s, ?\t, ?\n, ?\r],
    do: mod_tokenize(rest, acc)

  defp mod_tokenize("==" <> rest, acc), do: mod_tokenize(rest, [{:op, :eq} | acc])
  defp mod_tokenize("!=" <> rest, acc), do: mod_tokenize(rest, [{:op, :neq} | acc])
  defp mod_tokenize("<=" <> rest, acc), do: mod_tokenize(rest, [{:op, :lte} | acc])
  defp mod_tokenize(">=" <> rest, acc), do: mod_tokenize(rest, [{:op, :gte} | acc])
  defp mod_tokenize("<" <> rest, acc), do: mod_tokenize(rest, [{:op, :lt} | acc])
  defp mod_tokenize(">" <> rest, acc), do: mod_tokenize(rest, [{:op, :gt} | acc])
  defp mod_tokenize("+" <> rest, acc), do: mod_tokenize(rest, [{:op, :add} | acc])
  defp mod_tokenize("-" <> rest, acc), do: mod_tokenize(rest, [{:op, :sub} | acc])
  defp mod_tokenize("*" <> rest, acc), do: mod_tokenize(rest, [{:op, :mul} | acc])
  defp mod_tokenize("/" <> rest, acc), do: mod_tokenize(rest, [{:op, :div} | acc])
  defp mod_tokenize("%" <> rest, acc), do: mod_tokenize(rest, [{:op, :mod} | acc])
  defp mod_tokenize("(" <> rest, acc), do: mod_tokenize(rest, [:lparen | acc])
  defp mod_tokenize(")" <> rest, acc), do: mod_tokenize(rest, [:rparen | acc])
  defp mod_tokenize("\"" <> rest, acc), do: mod_read_string(rest, [], acc)

  defp mod_tokenize(<<c::utf8, _::binary>> = input, acc) when c in ?0..?9,
    do: mod_read_number(input, acc)

  defp mod_tokenize(_, _acc), do: {:error, :bad_token}

  defp mod_read_string("\"" <> rest, chars, acc) do
    str = chars |> Enum.reverse() |> IO.iodata_to_binary()
    mod_tokenize(rest, [{:str, str} | acc])
  end

  defp mod_read_string(<<"\\", c::utf8, rest::binary>>, chars, acc),
    do: mod_read_string(rest, [<<c::utf8>> | chars], acc)

  defp mod_read_string(<<c::utf8, rest::binary>>, chars, acc),
    do: mod_read_string(rest, [<<c::utf8>> | chars], acc)

  defp mod_read_string("", _chars, _acc), do: {:error, :unterminated_string}

  defp mod_read_number(input, acc) do
    case Regex.run(~r/^\d+(?:\.\d+)?/, input) do
      [tok] ->
        rest = binary_part(input, byte_size(tok), byte_size(input) - byte_size(tok))

        n =
          if String.contains?(tok, "."),
            do: String.to_float(tok),
            else: String.to_integer(tok)

        mod_tokenize(rest, [{:num, n} | acc])

      _ ->
        {:error, :bad_number}
    end
  end

  # --- parser: cmp := add (cmpop add)? · add := mul ((+|-) mul)* ·
  #             mul := atom ((*|/|%) atom)* · atom := num | str | (cmp) | -atom

  defp mod_parse_cmp(tokens) do
    case mod_parse_add(tokens) do
      {:ok, lhs, [{:op, op} | rest]} when op in [:eq, :neq, :lt, :lte, :gt, :gte] ->
        case mod_parse_add(rest) do
          {:ok, rhs, rest2} ->
            case mod_compare(op, lhs, rhs) do
              {:ok, bool} -> {:ok, bool, rest2}
              error -> error
            end

          error ->
            error
        end

      other ->
        other
    end
  end

  defp mod_parse_add(tokens) do
    case mod_parse_mul(tokens) do
      {:ok, v, rest} -> mod_add_loop(v, rest)
      error -> error
    end
  end

  defp mod_add_loop(v, [{:op, op} | rest]) when op in [:add, :sub] do
    case mod_parse_mul(rest) do
      {:ok, rhs, rest2} ->
        case mod_arith(op, v, rhs) do
          {:ok, v2} -> mod_add_loop(v2, rest2)
          error -> error
        end

      error ->
        error
    end
  end

  defp mod_add_loop(v, rest), do: {:ok, v, rest}

  defp mod_parse_mul(tokens) do
    case mod_parse_atom(tokens) do
      {:ok, v, rest} -> mod_mul_loop(v, rest)
      error -> error
    end
  end

  defp mod_mul_loop(v, [{:op, op} | rest]) when op in [:mul, :div, :mod] do
    case mod_parse_atom(rest) do
      {:ok, rhs, rest2} ->
        case mod_arith(op, v, rhs) do
          {:ok, v2} -> mod_mul_loop(v2, rest2)
          error -> error
        end

      error ->
        error
    end
  end

  defp mod_mul_loop(v, rest), do: {:ok, v, rest}

  defp mod_parse_atom([{:num, n} | rest]), do: {:ok, n, rest}
  defp mod_parse_atom([{:str, s} | rest]), do: {:ok, s, rest}

  # Unary minus: only reachable from a substituted negative VALUE ("-5").
  defp mod_parse_atom([{:op, :sub} | rest]) do
    case mod_parse_atom(rest) do
      {:ok, v, rest2} when is_number(v) -> {:ok, -v, rest2}
      {:ok, _v, _rest2} -> {:error, :unary_minus_on_string}
      error -> error
    end
  end

  defp mod_parse_atom([:lparen | rest]) do
    case mod_parse_cmp(rest) do
      {:ok, v, [:rparen | rest2]} -> {:ok, v, rest2}
      {:ok, _v, _rest2} -> {:error, :missing_rparen}
      error -> error
    end
  end

  defp mod_parse_atom(_), do: {:error, :expected_operand}

  defp mod_arith(:add, a, b) when is_number(a) and is_number(b), do: {:ok, a + b}
  defp mod_arith(:sub, a, b) when is_number(a) and is_number(b), do: {:ok, a - b}
  defp mod_arith(:mul, a, b) when is_number(a) and is_number(b), do: {:ok, a * b}
  defp mod_arith(:div, a, b) when is_number(a) and is_number(b) and b == 0, do: {:ok, 0}
  defp mod_arith(:div, a, b) when is_number(a) and is_number(b), do: {:ok, a / b}
  defp mod_arith(:mod, a, b) when is_number(a) and is_number(b) and b == 0, do: {:ok, 0}

  defp mod_arith(:mod, a, b) when is_integer(a) and is_integer(b),
    do: {:ok, Integer.mod(a, b)}

  defp mod_arith(:mod, a, b) when is_number(a) and is_number(b),
    do: {:ok, a - Float.floor(a / b) * b}

  defp mod_arith(_op, _a, _b), do: {:error, :non_numeric_arithmetic}

  # Equality tolerates mixed types (false, not crash); ordering requires numbers.
  defp mod_compare(:eq, a, b), do: {:ok, mod_eq?(a, b)}
  defp mod_compare(:neq, a, b), do: {:ok, not mod_eq?(a, b)}
  defp mod_compare(:lt, a, b) when is_number(a) and is_number(b), do: {:ok, a < b}
  defp mod_compare(:lte, a, b) when is_number(a) and is_number(b), do: {:ok, a <= b}
  defp mod_compare(:gt, a, b) when is_number(a) and is_number(b), do: {:ok, a > b}
  defp mod_compare(:gte, a, b) when is_number(a) and is_number(b), do: {:ok, a >= b}
  defp mod_compare(_op, _a, _b), do: {:error, :non_numeric_ordering}

  defp mod_eq?(a, b) when is_number(a) and is_number(b), do: a == b
  defp mod_eq?(a, b), do: a == b

  # ====================================================================
  # DEEP MAP TRAVERSAL
  # ====================================================================

  def deep_get(data, []), do: data

  def deep_get(data, [key | rest]) when is_map(data) do
    val = Map.get(data, key) || Map.get(data, try_atom(key))
    deep_get(val, rest)
  end

  def deep_get(_data, _keys), do: ""

  defp try_atom(str) do
    try do
      String.to_existing_atom(str)
    rescue
      ArgumentError -> nil
    end
  end

  # ====================================================================
  # AGGREGATION / FILTER HELPERS
  # ====================================================================

  # "all" / "any" / "" / nil means "show everything" — the common filter-tab
  # pattern. Case-insensitive: LLMs routinely emit "All" as a Select option
  # value, and a case-sensitive bypass silently filters EVERYTHING out
  # ("No launches match" with valid data behind it).
  def normalize_filter_value(nil), do: :all
  def normalize_filter_value(""), do: :all

  def normalize_filter_value(v) when is_binary(v) do
    if String.downcase(v) in ["all", "any"], do: :all, else: :filter
  end

  def normalize_filter_value(_), do: :filter

  # Loose equality for filter matching: strings compare case-insensitively so
  # an option value "spacex" still matches data "SpaceX". Non-strings compare
  # by string coercion (numbers, bools).
  def filter_eq?(a, b) do
    String.downcase(Autogenesis.ActionExecutor.Derivations.scalar(a)) == String.downcase(Autogenesis.ActionExecutor.Derivations.scalar(b))
  end

  # Resolve a "source" value into a list. Accepts a "$state.x.y" path, a BARE
  # state key, or an inline list literal. Always returns a list (empty if not).
  #
  # THE BARE-KEY CLAUSE IS LORE. `source` had TWO different meanings depending
  # on where it appeared, and nothing anywhere flagged the difference:
  #
  #   derived_keys: {"from":"array_sort","source":"items"}   -> compute_derivation
  #                 does Map.get(state, "items"). BARE key. Works.
  #   actions:      {"type":"array_sort","source":"items"}   -> came through here,
  #                 hit resolve_action_value's literal catch-all, got back the
  #                 STRING "items", failed the is_list guard, and returned [].
  #
  # So the action silently operated on an empty list: every aggregation wrote 0,
  # every array_filter_to blanked its target, and the screen bound to the result
  # rendered its empty state. No validator could see it — the shape is perfectly
  # well-formed — and the executor's own doctrine in ai.ex TEACHES the bare
  # spelling for actions (array_last / array_first / array_delta / export_data),
  # so the generator was following instructions.
  #
  # Rather than teach two conventions and police the difference, the engine now
  # accepts both everywhere. A "$"-path resolves as before; a bare key that
  # names a list in state resolves to that list; anything else is still [].
  def resolve_array(source, state) when is_binary(source) do
    case Autogenesis.ActionExecutor.Values.resolve_action_value(source, state, nil) do
      list when is_list(list) -> list
      # Not a $-path (or a $-path that resolved to a non-list): fall back to a
      # bare state key. Guarded on is_list so a genuine string literal — a
      # match_value, a label — can never masquerade as a collection.
      _ ->
        case Map.get(state, source) do
          list when is_list(list) -> list
          _ -> []
        end
    end
  end

  def resolve_array(source, _state) when is_list(source), do: source
  def resolve_array(_source, _state), do: []

  # Element at `idx` of a list (negative counts from the end), narrowed to a
  # single "field" when the action names one, and falling back to the action's
  # optional "default" (else nil) for an empty or out-of-range list. Shared by
  # array_last / array_first / array_nth.
  def pick_element(list, idx, action, state) when is_list(list) do
    case Enum.at(list, idx) do
      nil ->
        Autogenesis.ActionExecutor.Values.resolve_action_value(action["default"], state, action["payload"])

      el ->
        case action["field"] do
          f when is_binary(f) and f != "" -> get_field(el, f)
          _ -> el
        end
    end
  end

  def pick_element(_other, _idx, action, state),
    do: Autogenesis.ActionExecutor.Values.resolve_action_value(action["default"], state, action["payload"])

  # Pull a named field from an item that might be a map. Returns nil if
  # the item isn't a map or the field is missing.
  def get_field(item, field) when is_map(item), do: Map.get(item, field)
  def get_field(_, _), do: nil

  # Coerce any value to a number for math. Strings parse, nil/missing → 0.
  def numeric(value) when is_number(value), do: value

  def numeric(value) when is_binary(value) do
    case Float.parse(value) do
      {n, _} ->
        n

      :error ->
        case Integer.parse(value) do
          {n, _} -> n
          :error -> 0
        end
    end
  end

  def numeric(_), do: 0

  # Truthiness for array_toggle_field (and friends): treat nil/false/0/""/"false"
  # as false, everything else as true.
  def truthy(nil), do: false
  def truthy(false), do: false
  def truthy(0), do: false
  def truthy(""), do: false
  def truthy("false"), do: false
  def truthy(_), do: true
end
