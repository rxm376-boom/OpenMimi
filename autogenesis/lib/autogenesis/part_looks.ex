defmodule Autogenesis.PartLooks do
  @moduledoc """
  COMPONENT-CONTRACT-PLAN §9 – the platform parts' looks and slots, counted
  from the doors that are not the host's style sheet.

  The host's own door (the Look section and a slot's add area) is tracked
  where the node op lands (`BuildChannel.Editing.track_parts_and_pages/6`).
  Mimi reaches the same two fields through an edit – a preset is a prop the
  model is taught by name, a slot a list of blocks it may write – and until
  this nothing said how often it did. So the tree before and after an edit
  is compared, part by part (by nid), and the same funnel names fire with
  the door that made the change:

    * `part_preset_set` – part, preset ("" = back to the default), door;
    * `part_slot_filled` / `part_slot_emptied` – part, slot, block (the first
      block that arrived, or "" when one left), door.
    * `banner_fill_set` – fill ("page" | "own"; "" = back to the default),
      door (COVER-PLAN §1): a banner's "Behind the words". The host's own tap
      is counted by the app.
    * `banner_look_set` – layout, door; `cover_size_set` – size, door
      (COVER-PLAN §4): where a banner's cover sits and how big it is ("" =
      back to Auto). The host's own taps are counted by the app.
    * `section_title_size_set` – size, door (owner, Sep 30 2026): how big a
      section's title is drawn ("" = back to the default). The host's own
      taps are counted by the app.
    * `background_set`, `cover_tint_set`, `cover_motion_set` – the page's
      background and its cover, from the theme (COVER-PLAN §2, §5), when Mimi
      changed them. The host's own are counted by the app.

  A part that arrives with a preset already set counts as a preset set; a
  part that arrives with nothing in its slots counts as nothing. Never raises
  into the write it follows.
  """

  alias Autogenesis.{AstWalker, ComponentReference, Funnel}

  # The theme settings whose changes are counted (key, event, value's prop).
  @theme_tracked [
    {"background_source", "background_set", "value"},
    {"background_strength", "background_set", "value"},
    {"background_blur", "background_set", "value"},
    {"cover_tint", "cover_tint_set", "strength"},
    {"cover_motion", "cover_motion_set", "on"}
  ]

  # A block's props whose changes are counted (block type, prop, event,
  # value's prop).
  @node_tracked [
    {"Band", "fill", "banner_fill_set", "fill"},
    {"Band", "cover_layout", "banner_look_set", "layout"},
    {"Band", "cover_size", "cover_size_set", "size"},
    {"Section", "title_size", "section_title_size_set", "size"}
  ]

  def track_changes(build_id, user_id, before, after_ast, door) do
    old = parts(as_ast(before))
    new = parts(as_ast(after_ast))
    base = %{user_id: user_id, build_id: build_id}

    old_theme = theme(as_ast(before))
    new_theme = theme(as_ast(after_ast))

    for {key, event, prop} <- @theme_tracked, Map.get(old_theme, key) != Map.get(new_theme, key) do
      props = %{prop => Map.get(new_theme, key, ""), "door" => door}
      props = if event == "background_set", do: Map.put(props, "what", key), else: props
      Funnel.track(event, Map.put(base, :props, props))
    end

    # DECORATE-PLAN: a decoration added, changed or removed.
    Autogenesis.Decor.track_changes(build_id, user_id, before, after_ast, door)

    for {type, key, event, prop} <- @node_tracked do
      was = node_props(as_ast(before), type, key)

      for {nid, value} <- node_props(as_ast(after_ast), type, key), Map.get(was, nid, "") != value do
        Funnel.track(event, Map.put(base, :props, %{prop => value, "door" => door}))
      end
    end

    for {nid, %{type: type} = part} <- new do
      was = Map.get(old, nid, %{preset: nil, slots: %{}})

      if part.preset != was.preset and not (part.preset == nil and not Map.has_key?(old, nid)) do
        Funnel.track("part_preset_set", Map.put(base, :props, %{"part" => type, "preset" => part.preset || "", "door" => door}))
      end

      for name <- Enum.uniq(Map.keys(part.slots) ++ Map.keys(was.slots)) do
        now = Map.get(part.slots, name, [])
        then = Map.get(was.slots, name, [])

        cond do
          length(now) > length(then) ->
            Funnel.track("part_slot_filled", Map.put(base, :props, %{"part" => type, "slot" => name, "block" => List.first(now -- then) || List.last(now), "door" => door}))

          length(now) < length(then) ->
            Funnel.track("part_slot_emptied", Map.put(base, :props, %{"part" => type, "slot" => name, "block" => "", "door" => door}))

          true ->
            :ok
        end
      end
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc """
  Every platform part on a page, by nid: `%{nid => %{type, preset, slots}}`,
  where `slots` maps a slot name to the types of the blocks in it.
  """
  def parts(ast) when is_map(ast) do
    AstWalker.reduce_nodes(ast, %{}, fn
      %{"type" => type, "nid" => nid} = node, acc when is_binary(nid) ->
        if ComponentReference.part_contract(type) do
          Map.put(acc, nid, %{type: type, preset: preset(node), slots: slot_types(node)})
        else
          acc
        end

      _node, acc ->
        acc
    end)
  end

  def parts(_), do: %{}

  defp theme(%{"theme" => %{} = t}), do: t
  defp theme(_), do: %{}

  # One prop of every block of a type, by nid ("" when it has none).
  defp node_props(ast, type, key) do
    AstWalker.reduce_nodes(ast, %{}, fn
      %{"type" => ^type, "nid" => nid} = node, acc when is_binary(nid) ->
        Map.put(acc, nid, if(is_binary(node[key]), do: node[key], else: ""))

      _node, acc ->
        acc
    end)
  end

  defp preset(%{"preset" => p}) when is_binary(p) and p != "", do: p
  defp preset(_), do: nil

  defp slot_types(%{"slots" => %{} = slots}) do
    Map.new(slots, fn
      {name, list} when is_list(list) -> {name, for(%{"type" => t} <- list, do: t)}
      {name, _} -> {name, []}
    end)
  end

  defp slot_types(_), do: %{}

  defp as_ast(%{} = ast), do: ast

  defp as_ast(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp as_ast(_), do: %{}
end
