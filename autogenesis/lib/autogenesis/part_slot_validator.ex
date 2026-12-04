defmodule Autogenesis.PartSlotValidator do
  @moduledoc """
  A platform part's SLOTS (COMPONENT-CONTRACT-PLAN §4).

  The platform draws its parts (the Rsvp first, then the date vote and the
  next meeting card) and opens role-named slots inside them for decoration –
  a crest above the question, a picture beside the answer. Parts that take
  presets only have no slots at all. `ComponentReference.part_contracts/0` names each part's slots;
  this checks a page against it:

    * `"slots"` is a map, and each key is a slot the part declares – a slot
      the renderer does not draw would hold content nobody ever sees;
    * each slot is a LIST of blocks;
    * every block in a slot, and everything inside it, is a display block
      (`ComponentReference.slot_blocks/0`). Nothing a guest can tap sits
      beside the Going button, where it would read as part of answering.

  "slots" on a component that is not a platform part is left alone: the
  prop reference already tells the model which props a component reads.

  The preset needs no check here: it is an enum prop, so `PropEnumRepair`
  snaps a near-miss and drops anything else, and the part's default applies.
  """

  alias Autogenesis.{AstWalker, ComponentReference}

  def validate(ast) when is_map(ast) do
    errors =
      AstWalker.reduce_nodes(ast, [], fn
        %{"type" => type, "slots" => slots}, acc ->
          case ComponentReference.part_contract(type) do
            nil -> acc
            _ -> acc ++ slot_errors(type, slots)
          end

        _node, acc ->
          acc
      end)

    case errors do
      [] -> :ok
      errs -> {:error, Enum.uniq(errs)}
    end
  end

  def validate(_), do: :ok

  # A part that takes presets only (COMPONENT-CONTRACT-PLAN §5) has nowhere
  # to draw a slot, so any "slots" on it is content nobody sees.
  defp slot_errors(type, slots) when is_map(slots) and map_size(slots) > 0 do
    case ComponentReference.slots_for(type) do
      [] -> [~s|#{type} takes no slots – choose its look with "preset". Content in a slot here is never drawn.|]
      declared -> declared_slot_errors(type, slots, declared)
    end
  end

  defp slot_errors(_type, slots) when is_map(slots), do: []

  defp slot_errors(type, _slots),
    do: [~s|#{type} "slots" must be a map from slot name to a list of blocks (#{Enum.join(ComponentReference.slots_for(type), ", ")}).|]

  defp declared_slot_errors(type, slots, declared) do
    Enum.flat_map(slots, fn {name, contents} ->
      cond do
        name not in declared ->
          [~s|#{type} has no slot "#{name}" – its slots are #{Enum.join(declared, ", ")}. Content in any other slot is never drawn.|]

        not is_list(contents) ->
          [~s|#{type} slot "#{name}" must be a list of blocks.|]

        true ->
          contents |> Enum.flat_map(&block_errors(type, name, &1))
      end
    end)
  end

  # The block and everything inside it: a Flex or Container may arrange
  # display blocks, never smuggle a button in.
  defp block_errors(type, slot, %{"type" => t} = node) do
    own =
      if t in ComponentReference.slot_blocks(),
        do: [],
        else: [~s|#{type} slot "#{slot}" holds a #{t}. A slot takes display blocks only (#{Enum.join(ComponentReference.slot_blocks(), ", ")}) – nothing a guest taps sits inside a platform part.|]

    own ++ Enum.flat_map(AstWalker.child_nodes(node), &block_errors(type, slot, &1))
  end

  defp block_errors(type, slot, _),
    do: [~s|#{type} slot "#{slot}" holds something that is not a block.|]
end
