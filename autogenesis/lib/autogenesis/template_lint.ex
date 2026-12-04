defmodule Autogenesis.TemplateLint do
  @moduledoc """
  THE TEMPLATE SWEEP'S GUARD (walk, Journeys 11–16; owner, Oct 2 2026).

  Templates are prompt exemplars and the first page a gallery host gets, so
  what the walks found wrong in them is refused here rather than fixed once
  and left to come back. `scripts/validate_templates.exs` prints these beside
  the validator suite's errors, and `template_lint_test.exs` holds the whole
  corpus to them.

    * DOUBLED WORDS – an owner-only editor (`EditInline` gated
      `$context.is_owner`) of words another node on the same screen shows to
      everyone: the owner read every such line twice ("Where", "How it runs",
      "What to wear"). The guest copy is gated `!$context.is_owner`.
    * A TITLE SAID TWICE – a Q&A box titled as its section ("Ask the host /
      Ask the host"); renaming the section left the old words stacked under it.
    * A LIMIT CLAIMED WITH NO LIMIT – "The room has a cap…" on an event with
      no cap. A sentence about the cap is gated on `$context.event.capacity`
      (on itself or a parent).
    * A PULSE NAMING NOTHING – a `$state.x` in the pulse that is neither state
      nor a derived key resolves to "" on the home rail.
    * SAMPLES THAT DON'T EXIST – `"samples"` names state keys the clone clears
      (`Templates.clear_samples/2`); a typo would leave the sample on every
      real event.

  Pure over the decoded template file. Returns a list of sentences.
  """

  @owner_gate "$context.is_owner"
  @cap_claim ~r/\b(has a cap|is capped|once it'?s full|once we'?re full)\b/i

  def check(%{"ast" => %{} = ast} = doc) do
    doubled_words(ast) ++ echoed_titles(ast) ++ cap_claims(ast) ++ pulse_keys(ast) ++ samples(doc, ast)
  end

  def check(_), do: []

  # ── doubled words ─────────────────────────────────────────────────────────

  def doubled_words(ast) do
    for {name, screen} <- screens(ast),
        nodes = nodes(screen),
        keys = owner_edited(nodes),
        keys != MapSet.new(),
        shown <- shown_ungated(nodes, keys) do
      "doubled words on #{name}: #{shown} is shown to everyone and edited by the owner below it – gate the copy \"!#{@owner_gate}\""
    end
  end

  defp owner_edited(nodes) do
    for %{"type" => "EditInline", "visible_when" => @owner_gate, "bind" => b} <- nodes, is_binary(b), into: MapSet.new(), do: String.trim(b)
  end

  defp shown_ungated(nodes, keys) do
    Enum.flat_map(nodes, fn
      %{"type" => "EditInline"} ->
        []

      %{"type" => "KeyValue", "items" => items} when is_list(items) ->
        for %{} = it <- items, v = String.trim(to_string(it["value"] || "")), MapSet.member?(keys, v), not gated?(it), do: v

      %{} = n ->
        if gated?(n) do
          []
        else
          for k <- ~w(content title value text),
              v = n[k],
              is_binary(v),
              MapSet.member?(keys, String.trim(v)),
              not has_more?(n, k),
              do: String.trim(v)
        end
    end)
    |> Enum.uniq()
  end

  # A node whose bound words are only part of what it shows (a callout's title
  # over its own text) is not a copy of the editor.
  defp has_more?(n, k), do: Enum.any?(~w(content title subtitle children items) -- [k], &(n[&1] not in [nil, "", []]))

  # ── a title said twice ────────────────────────────────────────────────────

  def echoed_titles(ast) do
    for {_name, screen} <- screens(ast),
        %{"type" => "Section", "title" => t, "children" => kids} <- nodes(screen),
        is_binary(t) and is_list(kids),
        %{"type" => "QABox", "title" => ct} <- kids,
        is_binary(ct) and norm(ct) == norm(t) do
      "\"#{t}\" is the section's title and its Q&A box's – the box takes none"
    end
  end

  # ── a limit claimed with no limit ─────────────────────────────────────────

  def cap_claims(ast) do
    ast |> screens() |> Enum.flat_map(fn {_n, s} -> claims(s, false) end)
  end

  defp claims(%{} = n, gated_above) do
    gated = gated_above or capacity_gate?(n)

    own =
      for k <- ~w(content title subtitle text),
          v = n[k],
          is_binary(v) and Regex.match?(@cap_claim, v),
          not gated,
          do: "\"#{String.slice(v, 0, 60)}…\" claims a limit on an event that may have none – gate it on $context.event.capacity"

    own ++ Enum.flat_map(Map.values(n), &claims(&1, gated))
  end

  defp claims(l, gated) when is_list(l), do: Enum.flat_map(l, &claims(&1, gated))
  defp claims(_, _), do: []

  defp capacity_gate?(n),
    do: Enum.any?(~w(visible_when show hidden_when), &(is_binary(n[&1]) and String.contains?(n[&1], "capacity")))

  # ── a pulse naming nothing ────────────────────────────────────────────────

  def pulse_keys(ast) do
    known = MapSet.new(Map.keys(Map.get(ast, "state") || %{}) ++ Map.keys(Map.get(ast, "derived_keys") || %{}))

    case Map.get(ast, "pulse") do
      p when is_binary(p) ->
        for [_, key] <- Regex.scan(~r/\$state\.([A-Za-z0-9_]+)/, p), not MapSet.member?(known, key), uniq: true do
          "the pulse names $state.#{key}, which is neither state nor a derived key"
        end

      _ ->
        []
    end
  end

  # ── samples ───────────────────────────────────────────────────────────────

  def samples(doc, ast) do
    state = Map.get(ast, "state") || %{}

    case doc["samples"] do
      nil -> []
      l when is_list(l) -> for k <- l, not (is_binary(k) and Map.has_key?(state, k)), do: "samples names #{inspect(k)}, which is not a state key"
      _ -> ["samples is not a list"]
    end
  end

  # ── the walk ──────────────────────────────────────────────────────────────

  defp screens(ast), do: Map.to_list(Map.get(ast, "screens") || %{})

  defp nodes(%{} = n), do: [n | Enum.flat_map(Map.values(n), &nodes/1)]
  defp nodes(l) when is_list(l), do: Enum.flat_map(l, &nodes/1)
  defp nodes(_), do: []

  defp gated?(n), do: Enum.any?(~w(visible_when hidden_when show show_if visible_if), &Map.has_key?(n, &1))

  defp norm(s), do: s |> String.trim() |> String.downcase()
end
