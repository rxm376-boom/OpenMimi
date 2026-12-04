defmodule Autogenesis.Decor do
  @moduledoc """
  DECORATE-PLAN (owner, Sep 29 2026) – stickers, photos, words, the event's
  own drawings and GIFs placed on the event page.

  PAGE DESIGN, IN THE TREE. A decoration is placed in edit mode, waits for
  Save, and lives on the page's top-level block it was dropped on, as that
  block's `"decor"` list – so undo, version history and Mimi's edit lane all
  reach it, and it moves and goes with its block. It is an OWNER prop: a model
  round-trip never sees it and it is re-attached afterwards
  (`NodeIdentity`'s carried props).

  PINNED, NOT PAGE-POSITIONED. `x`/`y` are the item's centre as a share of
  its block's box, so it holds on a device and on a wide window, when words
  wrap, and when blocks are added or moved. `size` is a share of the page's
  column (capped in the renderer), so a sticker is the same size wherever it
  is pinned.

  One item:

      %{"id", "kind", "value", "x", "y", "size", "rot"}
        + words: "font" (heading | body | display), "tone" (text | accent | accent2)
        + photo / gif: "frame" (plain | print | taped)

  Kinds: sticker (one emoji), words (short, one line), photo (the host's
  own, https), gif (GIPHY only – their mark shows wherever one does,
  `Cover.attribution/1`), drawing (a figure of the event's own artwork, by
  index; a new drawing redraws it).

  THE DOORS. The host's sheet writes the whole list ("decor"); Mimi, who
  cannot see the page, adds ("decor_add", placed at a named spot with `at`)
  and removes by what it is ("decor_remove"). Every write comes through
  `normalize/1`, so nothing unvalidated is stored.
  """

  alias Autogenesis.{AstWalker, Funnel}

  @kinds ~w(sticker words photo gif drawing)
  @fonts ~w(heading body display)
  @tones ~w(text accent accent2)
  @frames ~w(plain print taped)
  @max_per_block 12
  @max_words 80

  # Where Mimi places what she adds: the spots a host would name.
  @spots %{
    "top-left" => {0.12, 0.15},
    "top" => {0.5, 0.12},
    "top-right" => {0.88, 0.15},
    "left" => {0.1, 0.5},
    "centre" => {0.5, 0.5},
    "center" => {0.5, 0.5},
    "right" => {0.9, 0.5},
    "bottom-left" => {0.12, 0.85},
    "bottom" => {0.5, 0.88},
    "bottom-right" => {0.88, 0.85}
  }

  # A size in words (Mimi's), per kind: small | medium | large.
  @sizes %{
    "sticker" => {0.08, 0.12, 0.18},
    "words" => {0.045, 0.06, 0.09},
    "photo" => {0.2, 0.3, 0.42},
    "gif" => {0.2, 0.3, 0.42},
    "drawing" => {0.14, 0.2, 0.3}
  }

  def kinds, do: @kinds
  def fonts, do: @fonts
  def tones, do: @tones
  def frames, do: @frames
  def spots, do: @spots |> Map.keys() |> Enum.reject(&(&1 == "center")) |> Enum.sort()
  def max_per_block, do: @max_per_block

  @doc """
  The list a block may store: every usable item validated, the unusable ones
  dropped, ids made unique, at most #{@max_per_block}.
  """
  def normalize(list) when is_list(list) do
    list
    |> Enum.map(&item/1)
    |> Enum.filter(&match?({:ok, _}, &1))
    |> Enum.map(fn {:ok, i} -> i end)
    |> Enum.uniq_by(& &1["id"])
    |> Enum.take(@max_per_block)
  end

  def normalize(_), do: []

  @doc "Mimi's add: what the block has, then the new items, normalized."
  def add(existing, new) do
    new = if is_map(new), do: [new], else: new
    if is_list(new), do: normalize(List.wrap(existing) ++ new), else: normalize(existing)
  end

  @doc "Mimi's remove: by id, or by what it is (\"🎉\", \"BYOB!\")."
  def remove(existing, key) when is_binary(key) do
    key = String.trim(key)
    existing |> normalize() |> Enum.reject(&(&1["id"] == key or String.downcase(&1["value"]) == String.downcase(key)))
  end

  def remove(existing, _), do: normalize(existing)

  @doc "One item, validated: `{:ok, item}` or `:error`."
  def item(%{} = raw) do
    kind = raw["kind"]

    with true <- kind in @kinds,
         {:ok, value} <- value(kind, raw["value"]) do
      {x, y} = place(raw)

      base = %{
        "id" => id(raw["id"]),
        "kind" => kind,
        "value" => value,
        "x" => x,
        "y" => y,
        "size" => size(kind, raw["size"]),
        "rot" => rot(raw["rot"])
      }

      {:ok, base |> Map.merge(extras(kind, raw))}
    else
      _ -> :error
    end
  end

  def item(_), do: :error

  defp value("sticker", v) when is_binary(v) do
    v = String.trim(v)

    if String.length(v) == 1 and byte_size(v) <= 32 and not Regex.match?(~r/[A-Za-z0-9\s]/u, v),
      do: {:ok, v},
      else: :error
  end

  defp value("words", v) when is_binary(v) do
    case v |> String.replace(~r/[\x00-\x1f\x7f]/u, " ") |> String.replace(~r/\s+/u, " ") |> String.trim() do
      "" -> :error
      t -> {:ok, String.slice(t, 0, @max_words)}
    end
  end

  defp value("photo", v) when is_binary(v), do: if(web_url?(v), do: {:ok, v}, else: :error)

  defp value("gif", v) when is_binary(v) do
    if web_url?(v) and Autogenesis.Cover.attribution(v) == :giphy, do: {:ok, v}, else: :error
  end

  defp value("drawing", v) when is_integer(v) and v in 0..11, do: {:ok, Integer.to_string(v)}

  defp value("drawing", v) when is_binary(v) do
    case Integer.parse(String.trim(v)) do
      {n, ""} when n in 0..11 -> {:ok, Integer.to_string(n)}
      _ -> :error
    end
  end

  defp value(_, _), do: :error

  defp web_url?(v) do
    byte_size(v) <= 2048 and not String.contains?(v, [" ", "\n"]) and
      match?(%URI{scheme: s, host: h} when s in ["https", "http"] and is_binary(h) and h != "", URI.parse(v))
  end

  # A named spot beats numbers (Mimi's door); numbers are the host's drag.
  defp place(%{"at" => at} = raw) when is_binary(at) do
    case Map.get(@spots, String.downcase(String.trim(at))) do
      {x, y} -> {x, y}
      nil -> place(Map.delete(raw, "at"))
    end
  end

  defp place(raw), do: {frac(raw["x"], 0.5), frac(raw["y"], 0.5)}

  # The centre, as a share of the block – a little past its edges is allowed
  # (a sticker on the banner's corner).
  defp frac(v, default) do
    case num(v) do
      n when is_number(n) -> n |> max(-0.1) |> min(1.1) |> Float.round(3)
      _ -> default
    end
  end

  defp size(kind, v) when v in ["small", "medium", "large"] do
    {s, m, l} = @sizes[kind]
    %{"small" => s, "medium" => m, "large" => l}[v]
  end

  defp size(kind, v) do
    case num(v) do
      n when is_number(n) -> n |> max(0.03) |> min(0.8) |> Float.round(3)
      _ -> elem(@sizes[kind], 1)
    end
  end

  defp rot(v) do
    case num(v) do
      n when is_number(n) -> n |> max(-180) |> min(180) |> round()
      _ -> 0
    end
  end

  defp extras("words", raw) do
    %{
      "font" => if(raw["font"] in @fonts, do: raw["font"], else: "display"),
      "tone" => if(raw["tone"] in @tones, do: raw["tone"], else: "text")
    }
  end

  defp extras(kind, raw) when kind in ["photo", "gif"] do
    %{"frame" => if(raw["frame"] in @frames, do: raw["frame"], else: "plain")}
  end

  defp extras(_, _), do: %{}

  defp id(v) when is_binary(v) do
    if Regex.match?(~r/^[A-Za-z0-9_-]{1,32}$/, v), do: v, else: id(nil)
  end

  defp id(_), do: "d" <> (:crypto.strong_rand_bytes(4) |> Base.encode32(case: :lower, padding: false))

  defp num(n) when is_number(n), do: n * 1.0

  defp num(s) when is_binary(s) do
    case Float.parse(String.trim(s)) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp num(_), do: nil

  @doc """
  Mimi's edit lane, taught in words: what she may place and where.
  """
  def teaching do
    """
    DECORATIONS (the host's stickers and words on the page) – only when the
    host asks ("put a 🎉 on the banner", "add 'BYOB!' by the bring list",
    "take the stickers off"). On a top-level block:
      "decor_add": [{"kind": "sticker", "value": "🎉", "at": "top-right"}]
        kind: sticker (one emoji) | words (short, one line; "font": heading |
        body | display, "tone": text | accent | accent2) | drawing ("value":
        the figure's number in the event's artwork, 0 first).
        at: #{Enum.join(spots(), " | ")}; "size": small | medium | large.
      "decor_remove": "🎉" (what it is) removes it; "decor": "" removes them all.
    Photos and GIFs are the host's to place by hand. Decorations are
    decoration: anything a guest must read goes in a block.
    """
  end

  # ==========================================================================
  # TELEMETRY – what changed, with its door
  # ==========================================================================

  @doc """
  Every block's decorations, by block nid then item id.
  """
  def by_block(ast) when is_map(ast) do
    AstWalker.reduce_nodes(ast, %{}, fn
      %{"nid" => nid, "decor" => list} = _node, acc when is_binary(nid) and is_list(list) ->
        Map.put(acc, nid, Map.new(for(%{"id" => id} = i <- list, is_binary(id), do: {id, i})))

      _node, acc ->
        acc
    end)
  end

  def by_block(_), do: %{}

  @doc """
  `decoration_added` / `decoration_changed` / `decoration_removed`, per item,
  with its door ("host" | "mimi"). A move to another block is one change
  (`what: repinned`). Never raises into the write it follows.
  """
  def track_changes(build_id, user_id, before, after_ast, door) do
    old = flat(by_block(as_ast(before)))
    new = flat(by_block(as_ast(after_ast)))
    base = %{user_id: user_id, build_id: build_id}

    for {id, {nid, i}} <- new do
      case Map.get(old, id) do
        nil ->
          Funnel.track("decoration_added", Map.put(base, :props, %{"kind" => i["kind"], "door" => door}))

        {old_nid, was} ->
          what = changed(old_nid, was, nid, i)
          if what, do: Funnel.track("decoration_changed", Map.put(base, :props, %{"kind" => i["kind"], "what" => what, "door" => door}))
      end
    end

    for {id, {_nid, i}} <- old, not Map.has_key?(new, id) do
      Funnel.track("decoration_removed", Map.put(base, :props, %{"kind" => i["kind"], "door" => door}))
    end

    :ok
  rescue
    _ -> :ok
  end

  defp flat(by_block), do: for({nid, items} <- by_block, {id, i} <- items, into: %{}, do: {id, {nid, i}})

  defp changed(old_nid, _was, nid, _i) when old_nid != nid, do: "repinned"

  defp changed(_, was, _, i) do
    cond do
      was["value"] != i["value"] -> "words"
      was["frame"] != i["frame"] -> "frame"
      was["font"] != i["font"] or was["tone"] != i["tone"] -> "style"
      was["size"] != i["size"] -> "size"
      was["rot"] != i["rot"] -> "turn"
      was["x"] != i["x"] or was["y"] != i["y"] -> "moved"
      true -> nil
    end
  end

  defp as_ast(%{} = ast), do: ast

  defp as_ast(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp as_ast(_), do: %{}
end
