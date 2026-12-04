defmodule Autogenesis.StatToneRepair do
  @moduledoc """
  Mechanical repair: a stat row whose tones are decoration, not status, loses
  them and falls back to the app's accent.

  ## The observation

  Across the shipped corpus, 7 of 16 stat rows that carry per-item tones use
  three or four DIFFERENT tones, in patterns like
  `["success", "info", "warning", "danger"]`. Four stats are not four statuses.
  That is a palette being cycled for variety, and it reads as one: a row of
  "Runs on / Club miles / My miles / My streak" wearing blue, teal, green and
  orange looks like four unrelated widgets rather than one instrument panel.

  The rows that read best have NO per-item tones at all — the renderer then
  paints every badge in `accent` (ast_renderer.dart: `_semanticTones.contains(tone)
  ? tone : "accent"`), which is why they look like a system. One accent, and the
  eye reads the NUMBERS.

  ## Why this can be mechanical

  Status is categorical, and categories repeat. If a row of N stats uses N
  distinct tones, the tone cannot be encoding status — a bijection between
  position and color is decoration by construction.

  That alone would be too blunt: "Overdue / Due today / Done" genuinely maps to
  danger/warning/success and is all-distinct. So the repair keeps the tone on any
  item whose label or caption actually speaks status (`@status_words`) and drops
  it everywhere else. The common outcome is the good one: a uniform accent row
  with a single meaningful exception, rather than a rainbow.

  Conservative by construction — it fires only on the all-distinct signature,
  never on a row that repeats a tone (which is evidence of real categories), and
  never on a row of fewer than 3 items (too little signal either way).

  Runs inside AstRepair.repair_all, wrapped in `safe`.
  """

  # Rows below this are ambiguous: two distinct tones is as likely to be a real
  # good/bad pair as it is decoration.
  @min_items 3

  # Slot names for the two components that carry per-item tones.
  @slots ~w(items stats)

  # Words whose presence means the tone is carrying information. Matched as
  # substrings on the item's label and caption, case-insensitively.
  @status_words ~w(
    overdue late due past missed miss fail failed error blocked urgent
    low empty out short remaining left pending waiting unpaid owed owing
    done complete completed finished paid ready active open closed
    won lost win loss ahead behind risk alert warning critical
  )

  def repair(ast) when is_map(ast), do: walk(ast)
  def repair(other), do: other

  defp walk(node) when is_map(node) do
    node
    |> maybe_flatten_tones()
    |> Map.new(fn {k, v} -> {k, walk(v)} end)
  end

  defp walk(list) when is_list(list), do: Enum.map(list, &walk/1)
  defp walk(other), do: other

  defp maybe_flatten_tones(node) do
    Enum.reduce(@slots, node, fn slot, acc ->
      case Map.get(acc, slot) do
        items when is_list(items) ->
          if decorative?(items), do: Map.put(acc, slot, strip_tones(items)), else: acc

        _ ->
          acc
      end
    end)
  end

  # The decorative signature: enough items to read as a set, every one of them
  # toned, and no tone used twice.
  defp decorative?(items) do
    tones = Enum.map(items, &tone_of/1)

    length(items) >= @min_items and
      Enum.all?(tones, &is_binary/1) and
      length(Enum.uniq(tones)) == length(tones)
  end

  defp tone_of(%{"tone" => t}) when is_binary(t), do: t
  defp tone_of(_), do: nil

  defp strip_tones(items) do
    Enum.map(items, fn item ->
      if is_map(item) and not status_bearing?(item), do: Map.delete(item, "tone"), else: item
    end)
  end

  defp status_bearing?(item) do
    text =
      [Map.get(item, "label"), Map.get(item, "caption")]
      |> Enum.filter(&is_binary/1)
      |> Enum.join(" ")
      |> String.downcase()

    Enum.any?(@status_words, &String.contains?(text, &1))
  end
end
