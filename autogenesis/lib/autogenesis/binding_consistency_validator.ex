defmodule Autogenesis.BindingConsistencyValidator do
  @moduledoc """
  Flags $local INPUT binds that are WRITTEN but never READ — the silent
  "form does nothing" bug. The classic slip: an input writes `$local.draft_x`
  while the submit action reads `$local.draft_y` (a typo), so the field renders
  fine but its value goes nowhere and the form is dead. No existing validator
  catches it (StateBindingValidator checks the opposite direction — that reads
  have writers), and a normal user can't fix a broken AST, so it must be caught
  before ship.

  DELIBERATELY CONSERVATIVE: an input bind is flagged ONLY when its full
  "$local.<key>" token appears EXACTLY ONCE in the entire serialized AST — i.e.
  the bind itself and nowhere else. Any read through any mechanism (an action's
  value_source/target, a derived_key source, a `show`/`visible_when`, a nested
  `.0`/`.field` access, another binding) adds an occurrence and clears the flag.
  So it under-flags rather than false-positives — it never rejects a working app.

  Note: CollectionForm removes this class structurally for CRUD forms (it owns
  its own drafts); this validator covers the hand-rolled forms that don't use it.
  """

  @input_types ~w(TextInput TextArea NumberInput SearchInput Select RadioGroup
                  MultiSelect Toggle Checkbox Slider DatePicker DateRangePicker
                  RangeSlider TagInput SegmentedControl Rating FileInput)

  def validate(ast) when is_map(ast) do
    json = Jason.encode!(ast)

    dead =
      ast
      |> collect_local_input_binds([])
      |> Enum.uniq()
      |> Enum.filter(fn bind -> occurrences(json, bind) <= 1 end)

    dead_errors =
      Enum.map(dead, fn b ->
        "Input binds \"#{b}\" but nothing reads it — the field is dead (usually a " <>
          "mis-typed draft key). Have an action/derived_key read #{b}, or bind the " <>
          "input to the key the action actually reads. (Or use CollectionForm, which " <>
          "owns its drafts so this can't happen.)"
      end)

    case dead_errors ++ shared_draft_errors(ast) do
      [] -> :ok
      errors -> {:error, errors}
    end
  end

  # ====================================================================
  # SHARED DRAFTS — an input bound to $state instead of $local.
  #
  # $state is SYNCED. An input bound there is not a draft, it is a broadcast:
  # every viewer shares one value, so two people filling the same form overwrite
  # each other keystroke by keystroke, and one person's half-finished pick is
  # visible to everyone. Drafts are per-viewer by definition — that is what
  # $local is for.
  #
  # A shipped build did exactly this with a "which book did you finish?" Select
  # bound to "$state.selected_book_id", AND declared the same key in BOTH the
  # "state" and "local" maps — the tell that the author knew where it belonged
  # and was pulled the other way.
  #
  # WHAT PULLS THEM: a derived_key may only source $state, so the moment an
  # author wants a derivation over the picked value (here: array_find the chosen
  # book to read its title/points) the draft looks like it has to be shared. It
  # does not — see the message below for the two correct routes.
  # AN INPUT ON $state IS NOT AUTOMATICALLY WRONG. When the bound value IS the
  # durable data — a saved dashboard note, a personal allergy list, a quiz
  # difficulty the whole class is meant to see — the input is the editor for
  # that value and $state is exactly right. Three shipped templates do this
  # deliberately, and an earlier draft of this check rejected all three.
  #
  # What makes it a DRAFT is evidence of a submit cycle: the key is cleared
  # after use (`clear_bind`), or it is consumed by an insert's value_source to
  # build a record. Those are per-viewer working values by definition, and
  # sharing them means two people overwrite each other mid-edit.
  defp draft_key?(ast, bind, json) do
    String.contains?(json, "\"clear_bind\":\"#{bind}\"") or consumed_by_insert?(ast, bind)
  end

  @insert_types ~w(collection_insert collection_upsert array_push array_add)

  defp consumed_by_insert?(%{} = node, bind) do
    here =
      case {node["type"], node["value_source"]} do
        {t, %{} = vs} when t in @insert_types -> String.contains?(Jason.encode!(vs), bind)
        _ -> false
      end

    here or Enum.any?(node, fn {_k, v} -> consumed_by_insert?(v, bind) end)
  end

  defp consumed_by_insert?(list, bind) when is_list(list),
    do: Enum.any?(list, &consumed_by_insert?(&1, bind))

  defp consumed_by_insert?(_other, _bind), do: false

  defp shared_draft_errors(ast) do
    json = Jason.encode!(ast)

    declared_local =
      case Map.get(ast, "local") do
        %{} = m -> MapSet.new(Map.keys(m))
        _ -> MapSet.new()
      end

    ast
    |> collect_state_input_binds([])
    |> Enum.uniq()
    |> Enum.filter(fn {_type, bind} -> draft_key?(ast, bind, json) end)
    |> Enum.map(fn {type, bind} ->
      key = String.replace_prefix(bind, "$state.", "")

      both =
        if MapSet.member?(declared_local, key) do
          " The same key is ALSO declared in \"local\", which is where this belongs."
        else
          ""
        end

      "<#{type}> binds \"#{bind}\" — an input must never write shared state. " <>
        "$state is synced to every viewer, so this is not a draft but a broadcast: " <>
        "two people using the form overwrite each other mid-edit, and an unsubmitted " <>
        "pick shows up on everyone's screen. Bind \"$local.#{key}\" instead.#{both} " <>
        "IF A DERIVED KEY NEEDS THE PICKED VALUE (derived_keys can only source " <>
        "$state — the usual reason a draft gets pushed into shared state), do NOT " <>
        "share the draft. Either pass the value through the control that already " <>
        "knows it and read \"$action_payload\" in the action, or stamp the fields you " <>
        "need into the record at write time. Only a value every viewer is genuinely " <>
        "meant to see at once — a shared phase, a group-wide filter the whole room " <>
        "watches — belongs in $state."
    end)
  end

  defp collect_state_input_binds(%{} = node, acc) do
    acc =
      case {node["type"], node["bind"]} do
        {t, b} when is_binary(t) and is_binary(b) ->
          if t in @input_types and String.starts_with?(b, "$state.") do
            [{t, b} | acc]
          else
            acc
          end

        _ ->
          acc
      end

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_state_input_binds(v, a) end)
  end

  defp collect_state_input_binds(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_state_input_binds/2)

  defp collect_state_input_binds(_other, acc), do: acc

  def validate(_), do: :ok

  # Collect every "$local.<key>" bound by an INPUT node (the write side).
  defp collect_local_input_binds(%{} = node, acc) do
    acc =
      case {node["type"], node["bind"]} do
        {t, b}
        when is_binary(t) and is_binary(b) ->
          if t in @input_types and String.starts_with?(b, "$local.") do
            [b | acc]
          else
            acc
          end

        _ ->
          acc
      end

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_local_input_binds(v, a) end)
  end

  defp collect_local_input_binds(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_local_input_binds/2)

  defp collect_local_input_binds(_other, acc), do: acc

  # Count non-overlapping occurrences of `sub` in `str`.
  defp occurrences(str, sub) do
    str |> String.split(sub) |> length() |> Kernel.-(1)
  end
end
