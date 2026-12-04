defmodule Autogenesis.AI.JsonRepair do
  @moduledoc """
  Mechanical JSON repair for model output that is not quite JSON (the fast generator has no JSON-constrained decoding).

  Split out of `Autogenesis.AI` (CLEANUP-PLAN, section 7). Plumbing only: the
  doctrine, every note and every other text the model receives stay in `ai.ex`.
  """


  # ====================================================================
  # MECHANICAL JSON REPAIR
  # ====================================================================
  # The fast generator (Cerebras, no JSON-constrained decoding) occasionally
  # emits a syntactically-invalid blob for a large AST: a stray/unescaped quote
  # deep in a string, a trailing comma, a missing comma between values, a raw
  # control char in a string, or a truncated tail (unclosed braces/brackets).
  # A single deterministic pass fixes all of those — instant, free, no model
  # round-trip — so extract_envelope recovers a REAL app instead of shipping a
  # fallback. It is conservative: it only ESCAPES, INSERTS separators, or CLOSES
  # containers; it never deletes content or reinterprets a value. If a decode
  # still fails after this, the caller falls back as before.
  #
  # acc is a REVERSED codepoint list (head = most recently emitted char). stack
  # holds the pending closers (head = innermost open container).
  @value_enders MapSet.new(~c(0123456789) ++ [?", ?}, ?], ?e, ?l])

  def repair_json_syntax(str) when is_binary(str) do
    chars = str |> String.trim() |> strip_code_fence() |> String.to_charlist()
    {acc, in_str?, stack} = scan_json(chars, [], false, [])
    acc = if in_str?, do: [?" | acc], else: acc
    body = acc |> Enum.reverse() |> List.to_string()
    body <> List.to_string(stack)
  end

  defp strip_code_fence(str) do
    case Regex.run(~r/```(?:json)?\s*\n(.*?)\n```/s, str) do
      [_, inner] -> inner
      _ -> str
    end
  end

  # --- inside a string literal ---
  # Escaped pair: emit both bytes verbatim.
  defp scan_json([?\\, next | rest], acc, true, stack),
    do: scan_json(rest, [next, ?\\ | acc], true, stack)

  defp scan_json([?" | rest], acc, true, stack) do
    # A real close is followed (after whitespace) by , : } ] or EOF; anything
    # else means this quote is literal text the model forgot to escape.
    case next_significant(rest) do
      c when c in [?,, ?:, ?}, ?], nil] -> scan_json(rest, [?" | acc], false, stack)
      _ -> scan_json(rest, [?", ?\\ | acc], true, stack)
    end
  end

  defp scan_json([?\n | rest], acc, true, stack), do: scan_json(rest, [?n, ?\\ | acc], true, stack)
  defp scan_json([?\r | rest], acc, true, stack), do: scan_json(rest, [?r, ?\\ | acc], true, stack)
  defp scan_json([?\t | rest], acc, true, stack), do: scan_json(rest, [?t, ?\\ | acc], true, stack)
  defp scan_json([c | rest], acc, true, stack), do: scan_json(rest, [c | acc], true, stack)

  # --- outside a string ---
  defp scan_json([c | rest], acc, false, stack) when c in [?\s, ?\t, ?\n, ?\r],
    do: scan_json(rest, [c | acc], false, stack)

  # A new value/key token starting right after a completed value ⇒ missing comma.
  defp scan_json([c | _] = all, acc, false, stack)
       when c in [?", ?{, ?[, ?-, ?t, ?f, ?n] or (c >= ?0 and c <= ?9) do
    acc = if MapSet.member?(@value_enders, last_significant(acc)), do: [?, | acc], else: acc
    emit_token(all, acc, stack)
  end

  defp scan_json([?, | rest], acc, false, stack) do
    # Drop a trailing comma (next significant char closes a container).
    case next_significant(rest) do
      c when c in [?}, ?]] -> scan_json(rest, acc, false, stack)
      _ -> scan_json(rest, [?, | acc], false, stack)
    end
  end

  # A CLOSER IS ONLY VALID IF IT MATCHES WHAT IS OPEN.
  #
  # This popped blindly and emitted the character whatever the stack said, so the
  # two most common structural breaks a model makes both survived the repair and
  # came back out as the SAME Jason error: one closing brace too many (nothing is
  # open, and copying it through cannot ever parse), and the wrong closer for the
  # innermost container (a "}" where a "]" is owed, which also left the array
  # open forever). Neither branch can fire on valid JSON — a well-formed document
  # never reaches a closer with an empty or mismatched stack — so this only ever
  # touches input that was already broken.
  defp scan_json([c | rest], acc, false, stack) when c in [?}, ?]] do
    case stack do
      [^c | t] ->
        scan_json(rest, [c | acc], false, t)

      # Nothing is open. The only possible repair is to leave it out; the module
      # is otherwise non-deleting, and a closer with no opener is not content.
      [] ->
        scan_json(rest, acc, false, [])

      # Wrong closer: take it as the RIGHT one. The slip a model makes here is
      # typing the wrong character, not closing early — "[1, 2}" means "[1, 2]"
      # and the document goes on from there. Keeping the stray as well produced
      # "[1, 2]}" and a document that then had extra data after the root, which
      # is the same failure one character later. Anything genuinely left open is
      # still closed by the stack flush at end of input, so this handles the
      # closed-early reading too.
      [want | t] ->
        scan_json(rest, [want | acc], false, t)
    end
  end

  defp scan_json([c | rest], acc, false, stack), do: scan_json(rest, [c | acc], false, stack)

  defp scan_json([], acc, in_str?, stack), do: {acc, in_str?, stack}

  # Emit the value/key-starting char, opening a string or pushing a closer.
  defp emit_token([?" | rest], acc, stack), do: scan_json(rest, [?" | acc], true, stack)
  defp emit_token([?{ | rest], acc, stack), do: scan_json(rest, [?{ | acc], false, [?} | stack])
  defp emit_token([?[ | rest], acc, stack), do: scan_json(rest, [?[ | acc], false, [?] | stack])
  defp emit_token([c | rest], acc, stack), do: scan_json(rest, [c | acc], false, stack)

  defp next_significant([c | rest]) when c in [?\s, ?\t, ?\n, ?\r], do: next_significant(rest)
  defp next_significant([c | _]), do: c
  defp next_significant([]), do: nil

  defp last_significant([c | rest]) when c in [?\s, ?\t, ?\n, ?\r], do: last_significant(rest)
  defp last_significant([c | _]), do: c
  defp last_significant([]), do: nil
end
