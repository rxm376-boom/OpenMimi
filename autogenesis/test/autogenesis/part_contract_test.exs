defmodule Autogenesis.PartContractTest do
  @moduledoc """
  COMPONENT-CONTRACT-PLAN §4 (Sep 24 2026): a platform part keeps its core
  and opens a PRESET (its look, by name) and SLOTS (display blocks inside it).
  One table in the catalog; the prompt, the enum repair, the validator, the
  tree walker and the host's style door all read it.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{AstWalker, ComponentReference, PartSlotValidator, PropEnumRepair, Templates, ValidatorSuite}
  alias Autogenesis.Builds.Draft

  defp page(rsvp), do: %{"ui" => %{"type" => "Page", "nid" => "n_page", "children" => [Map.merge(%{"type" => "Rsvp", "nid" => "n_rsvp"}, rsvp)]}}
  defp rsvp(ast), do: get_in(ast, ["ui", "children", Access.at(0)])

  describe "the table" do
    test "the Rsvp's presets and slots, and the default" do
      assert ComponentReference.presets_for("Rsvp") == ~w(card compact poster list)
      assert ComponentReference.slots_for("Rsvp") == ~w(header aside footer)
      assert ComponentReference.default_preset("Rsvp") == "card"
      assert ComponentReference.presets_for("Text") == []
    end

    test "the prompt teaches each preset and slot by name, and no longer the old layout" do
      block = ComponentReference.reference_block()
      assert block =~ "PLATFORM PARTS"
      for name <- ComponentReference.presets_for("Rsvp") ++ ComponentReference.slots_for("Rsvp"), do: assert(block =~ "      #{name} – ")

      [line] = block |> String.split("\n") |> Enum.filter(&String.starts_with?(String.trim_leading(&1), "Rsvp:"))
      assert line =~ "preset(card|compact|poster|list)"
      assert line =~ "slots{"
      refute line =~ "layout"
    end
  end

  describe "slots are real children" do
    test "the walker reaches a slot's blocks, so every validator sees them" do
      node = %{"type" => "Rsvp", "slots" => %{"header" => [%{"type" => "Text", "content" => "Hi"}], "footer" => []}}
      assert [%{"type" => "Text"}] = AstWalker.child_nodes(node)

      # A made-up component inside a slot is caught by the ordinary type check –
      # which only works because the walker descends into slots.
      bad = page(%{"slots" => %{"header" => [%{"type" => "Sparkles"}]}})
      assert Enum.any?(ValidatorSuite.flat(bad), &(&1 =~ "Sparkles"))
      # The negative control: the same page without it is clean of that error.
      refute Enum.any?(ValidatorSuite.flat(page(%{})), &(&1 =~ "Sparkles"))
    end

    test "the rewrite walker keeps a slot's blocks and repairs inside them" do
      ast = page(%{"slots" => %{"aside" => [%{"type" => "Text", "content" => "x", "tone" => "Success"}]}})
      assert %{"slots" => %{"aside" => [%{"tone" => "success"}]}} = ast |> PropEnumRepair.repair() |> rsvp()
    end
  end

  describe "PartSlotValidator" do
    test "display blocks in declared slots pass" do
      ok = page(%{"slots" => %{"header" => [%{"type" => "Image", "src" => "x.png"}], "aside" => [%{"type" => "Flex", "children" => [%{"type" => "Text", "content" => "a"}]}]}})
      assert PartSlotValidator.validate(ok) == :ok
    end

    test "a slot the part does not have is refused" do
      assert {:error, [msg]} = PartSlotValidator.validate(page(%{"slots" => %{"banner" => []}}))
      assert msg =~ ~s|no slot "banner"|
    end

    test "nothing a guest taps goes in a slot, not even inside a Flex" do
      assert {:error, [msg]} = PartSlotValidator.validate(page(%{"slots" => %{"footer" => [%{"type" => "Button", "label" => "Go"}]}}))
      assert msg =~ "holds a Button"

      nested = page(%{"slots" => %{"footer" => [%{"type" => "Flex", "children" => [%{"type" => "Button", "label" => "Go"}]}]}})
      assert {:error, [msg]} = PartSlotValidator.validate(nested)
      assert msg =~ "holds a Button"
    end

    test "a slot must be a list, and slots a map" do
      assert {:error, [msg]} = PartSlotValidator.validate(page(%{"slots" => %{"header" => %{"type" => "Text"}}}))
      assert msg =~ "must be a list"
      assert {:error, [msg]} = PartSlotValidator.validate(page(%{"slots" => ["x"]}))
      assert msg =~ ~s|"slots" must be a map|
    end

    test "it runs in the validator battery" do
      assert Enum.any?(ValidatorSuite.flat(page(%{"slots" => %{"banner" => []}})), &(&1 =~ "no slot"))
    end
  end

  describe "adding a block into a slot (edit mode)" do
    defp insert(ast, path, id), do: Draft.apply_node_op(ast, "insert", path, id, %{}, [])
    defp slot_path(name, i), do: ["ui", "children", 0, "slots", name, i]

    test "a display block lands in the part's slot, making the slots map" do
      assert {:ok, out} = insert(page(%{}), slot_path("header", 0), "text")
      assert [%{"type" => "Text"}] = rsvp(out)["slots"]["header"]

      # A second one goes after it, and it can be taken out again.
      assert {:ok, out} = insert(out, slot_path("header", 1), "divider")
      assert [%{"type" => "Text"}, %{"type" => "Divider"}] = rsvp(out)["slots"]["header"]
      assert {:ok, out} = Draft.apply_node_op(out, "delete", slot_path("header", 1), "Divider", %{}, [])
      assert [%{"type" => "Text"}] = rsvp(out)["slots"]["header"]
    end

    test "a slot the part does not have, or a block a guest taps, is refused" do
      assert {:error, :bad_path} = insert(page(%{}), slot_path("banner", 0), "text")
      assert {:error, :bad_path} = insert(page(%{}), slot_path("header", 0), "checklist")
    end

    test "only a platform part has slots" do
      text_page = %{"ui" => %{"type" => "Page", "children" => [%{"type" => "Text", "content" => "hi"}]}}
      assert {:error, :bad_path} = insert(text_page, slot_path("header", 0), "text")
    end
  end

  describe "the preset" do
    test "an unknown preset drops to the default; a near miss snaps" do
      assert rsvp(PropEnumRepair.repair(page(%{"preset" => "billboard"})))["preset"] == nil
      assert rsvp(PropEnumRepair.repair(page(%{"preset" => "Poster"})))["preset"] == "poster"
    end

    test "the old layout becomes the preset it always meant" do
      assert %{"preset" => "compact"} = out = rsvp(PropEnumRepair.repair(page(%{"layout" => "compact"})))
      refute Map.has_key?(out, "layout")
      assert %{"preset" => "card"} = rsvp(PropEnumRepair.repair(page(%{"layout" => "full"})))
      # A preset already there wins; the old key still goes.
      assert %{"preset" => "poster"} = out = rsvp(PropEnumRepair.repair(page(%{"layout" => "compact", "preset" => "poster"})))
      refute Map.has_key?(out, "layout")
    end

    test "the host's style door takes exactly the part's presets" do
      set = fn ast, v -> Draft.apply_node_op(ast, "set_style", ["ui", "children", 0], "Rsvp", %{"nid" => "n_rsvp", "preset" => v}) end
      {:ok, out} = set.(page(%{}), "list")
      assert rsvp(out)["preset"] == "list"
      {:ok, out} = set.(out, "billboard")
      assert rsvp(out)["preset"] == "list"
    end

    test "every shell's Rsvp names its preset and no longer says layout" do
      for archetype <- ~w(gathering day_of decision series trip) do
        text = Jason.encode!(Templates.shell_for(archetype)["ast"])
        assert text =~ ~s|"preset":"compact"|, archetype
        refute text =~ ~s|"layout":"compact"|, archetype
      end
    end
  end

  # COMPONENT-CONTRACT-PLAN §5, the later waves: the date vote and the next
  # meeting card take presets AND slots; the memory parts and the rest take
  # presets only. The same table, the same readers.
  describe "the later waves" do
    # The place vote joined the date vote (owner, Sep 25 2026).
    @with_slots ~w(Rsvp DatePoll PlaceVote NextUp PhotoDrop)
    @presets_only ~w(Guestbook QABox StickerWall PayButton Countdown ProfileHeader WeatherCard AirQualityCard Scoreboard Map)

    defp part_page(node), do: %{"ui" => %{"type" => "Page", "nid" => "n_page", "children" => [Map.put(node, "nid", "n_part")]}}
    defp part(ast), do: get_in(ast, ["ui", "children", Access.at(0)])

    test "every part is in the table with its presets, its default and its slots" do
      assert Enum.sort(Map.keys(ComponentReference.part_contracts())) == Enum.sort(@with_slots ++ @presets_only)

      for type <- @with_slots ++ @presets_only do
        presets = ComponentReference.presets_for(type)
        assert ComponentReference.default_preset(type) in presets, type
        # 3–4 looks a part; the host header keeps its seven layouts as presets.
        if type == "ProfileHeader",
          do: assert(presets == ~w(banner poster polaroid minimal centered compact split)),
          else: assert(length(presets) in 3..4, type)
      end

      assert ComponentReference.slots_for("PhotoDrop") == ~w(header footer)
      for type <- @with_slots -- ["PhotoDrop"], do: assert(ComponentReference.slots_for(type) == ~w(header aside footer), type)
      for type <- @presets_only, do: assert(ComponentReference.slots_for(type) == [], type)
    end

    test "each part's preset set is the enum the repair and the style door read" do
      for {type, _} <- ComponentReference.part_contracts() do
        assert get_in(ComponentReference.prop_enums(), [type, "preset"]) == ComponentReference.presets_for(type), type
      end
    end

    test "the prompt names every part's presets, and says which take no slots" do
      block = ComponentReference.part_contract_block()

      for {type, c} <- ComponentReference.part_contracts() do
        assert block =~ "    #{type}\n", type
        for {name, _} <- c.presets, do: assert(block =~ "      #{name} – ", "#{type} #{name}")
      end

      [countdown] = Regex.run(~r/    Countdown\n(?:.*\n)*?    no slots/, block)
      assert countdown =~ "tile"
      [date_poll] = Regex.run(~r/    DatePoll\n(?:.*\n)*?    "slots":/, block)
      assert date_poll =~ "calendar"
    end

    test "a slot on a part that takes presets only is refused; a date vote's slot is fine" do
      assert {:error, [msg]} = PartSlotValidator.validate(part_page(%{"type" => "Guestbook", "collection" => "g", "slots" => %{"header" => []}}))
      assert msg =~ "takes no slots"

      ok = part_page(%{"type" => "DatePoll", "collection" => "v", "options" => "$state.days", "slots" => %{"aside" => [%{"type" => "Image", "src" => "x.png"}]}})
      assert PartSlotValidator.validate(ok) == :ok

      tapped = part_page(%{"type" => "NextUp", "slots" => %{"footer" => [%{"type" => "Button", "label" => "Go"}]}})
      assert {:error, [msg]} = PartSlotValidator.validate(tapped)
      assert msg =~ "holds a Button"

      # An empty map says nothing either way.
      assert PartSlotValidator.validate(part_page(%{"type" => "Countdown", "to" => "2031-01-01", "slots" => %{}})) == :ok
    end

    test "the host adds into a date vote's slot, never into a presets-only part" do
      insert = fn ast, path -> Draft.apply_node_op(ast, "insert", path, "text", %{}, []) end
      path = fn name -> ["ui", "children", 0, "slots", name, 0] end

      assert {:ok, out} = insert.(part_page(%{"type" => "DatePoll", "collection" => "v", "options" => "$state.days"}), path.("header"))
      assert [%{"type" => "Text"}] = part(out)["slots"]["header"]
      assert {:ok, out} = insert.(part_page(%{"type" => "NextUp"}), path.("footer"))
      assert [%{"type" => "Text"}] = part(out)["slots"]["footer"]

      assert {:error, :bad_path} = insert.(part_page(%{"type" => "Countdown", "to" => "2031-01-01"}), path.("header"))
    end

    test "the host's style door takes each part's own presets, and a preset on a block that is no part is dropped" do
      set = fn ast, type, v -> Draft.apply_node_op(ast, "set_style", ["ui", "children", 0], type, %{"nid" => "n_part", "preset" => v}) end

      {:ok, out} = set.(part_page(%{"type" => "Guestbook", "collection" => "g"}), "Guestbook", "notes")
      assert part(out)["preset"] == "notes"
      # Another part's preset is not this one's.
      {:ok, out} = set.(out, "Guestbook", "calendar")
      assert part(out)["preset"] == "notes"

      {:ok, out} = set.(part_page(%{"type" => "DatePoll", "collection" => "v", "options" => "$state.days"}), "DatePoll", "calendar")
      assert part(out)["preset"] == "calendar"

      {:ok, out} = set.(part_page(%{"type" => "Text", "content" => "hi"}), "Text", "card")
      refute Map.has_key?(part(out), "preset")
    end

    test "the host header's old layout becomes the preset it always meant" do
      out = part(PropEnumRepair.repair(part_page(%{"type" => "ProfileHeader", "layout" => "polaroid"})))
      assert out["preset"] == "polaroid"
      refute Map.has_key?(out, "layout")

      # A preset already there wins; the old key still goes.
      out = part(PropEnumRepair.repair(part_page(%{"type" => "ProfileHeader", "layout" => "split", "preset" => "minimal"})))
      assert out["preset"] == "minimal"
      refute Map.has_key?(out, "layout")

      # An unknown preset drops to the default, a near miss snaps – on every part.
      assert part(PropEnumRepair.repair(part_page(%{"type" => "NextUp", "preset" => "billboard"})))["preset"] == nil
      assert part(PropEnumRepair.repair(part_page(%{"type" => "NextUp", "preset" => "Ticket"})))["preset"] == "ticket"
    end

    test "Mimi's edits are read part by part: a look changed, a slot filled" do
      before = part_page(%{"type" => "NextUp"})
      after_ast = part_page(%{"type" => "NextUp", "preset" => "ticket", "slots" => %{"header" => [%{"type" => "Image", "src" => "x"}]}})

      assert %{"n_part" => %{type: "NextUp", preset: nil, slots: %{}}} = Autogenesis.PartLooks.parts(before)
      assert %{"n_part" => %{preset: "ticket", slots: %{"header" => ["Image"]}}} = Autogenesis.PartLooks.parts(after_ast)
      # A block that is not a part is not read.
      assert Autogenesis.PartLooks.parts(part_page(%{"type" => "Text", "content" => "x"})) == %{}
    end
  end
end
