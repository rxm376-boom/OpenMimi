defmodule Autogenesis.ShellAfterlifeTest do
  @moduledoc """
  AFTER-PLAN §3: EVERY EVENT GETS AN AFTERLIFE — and, since UX-AUDIT M5, the
  platform's drop is where its photographs go.

  A new event composed through the front door starts as its archetype's shell.
  AFTER-PLAN gave all six a memories section, each with its own one-photo
  picker: pick one, tap "Put it up", repeat, pictures only. Declaring that
  gallery switched the platform's drop OFF (a declared pointer is the drop's
  opt-out), so every new event got the worse uploader — the drop takes twenty
  at a time, plays video, and carries hearts, Save all and the host's approval.

  So the shells declare NO pointer. The platform is the photo home, and the
  renderer draws its drop INSIDE the section that is about what the event
  leaves behind, under that section's own heading and words. What stays the
  shell's own is what is shaped to the occasion: the words, and a shelf for
  the files an occasion keeps (a playlist, the running scores, receipts).

  Pinned here, each a different failure:

    * every archetype HAS a shell;
    * no shell declares a memories pointer or builds its own photo picker —
      either would switch the drop off or sit beside it as a worse second door;
    * the platform offers every shape a home, so the drop is actually there;
    * one section reads as memories, shown on the day and leading after, and
      hidden beforehand with a line in its place;
    * the file shelf is real: guests can add to it and the page loads it;
    * the six are NOT COPIES of one another.

  Pure — no DB. Reads the docs off disk through `Templates`, the same way the
  create path does.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Archetype, Memories, PagePhase, SectionRole, Templates}

  @photo_surfaces ~w(PhotoGallery Collage MemoryGrid PhotoWall)

  defp shells do
    for {archetype, slug} <- Templates.shell_slugs() do
      doc = Templates.get_by_slug(slug)
      assert is_map(doc), "#{slug} is named in @shell_slugs and is not on disk"
      {archetype, slug, doc}
    end
  end

  defp home(doc), do: get_in(doc, ["ast", "screens", "home", "children"]) || []

  # The memories section lives on the Memories page – the screen "after"
  # (COMPONENT-CONTRACT-PLAN §1).
  defp memories_page(doc), do: get_in(doc, ["ast", "screens", "after", "children"]) || []

  defp memories_sections(doc) do
    for node <- memories_page(doc), is_map(node), node["role"] == "memories", do: node
  end

  defp nodes(%{} = n), do: [n | Enum.flat_map(Map.values(n), &nodes/1)]
  defp nodes(list) when is_list(list), do: Enum.flat_map(list, &nodes/1)
  defp nodes(_), do: []

  describe "every archetype has a shell" do
    test "the map covers the whole vocabulary, with nothing left over" do
      assert Enum.sort(Map.keys(Templates.shell_slugs())) == Enum.sort(Archetype.all())
    end

    test "and `front_door_shell` can therefore reach one for every shape" do
      for a <- Archetype.all() do
        assert is_map(Templates.shell_for(a)), "the #{a} shape has no shell to start from"
      end
    end
  end

  describe "the photographs go to the platform's drop" do
    test "no shell declares a memories pointer, which would switch the drop off" do
      for {archetype, slug, doc} <- shells() do
        assert Memories.spec(doc["ast"]) == nil,
               "#{slug} (#{archetype}) declares a memories pointer, so its guests get a page picker instead of the drop"
      end
    end

    test "and no shell builds its own photo picker or gallery beside it" do
      for {_archetype, slug, doc} <- shells() do
        found =
          for %{"type" => t} = n <- nodes(home(doc) ++ memories_page(doc)),
              t in @photo_surfaces or (t == "FileInput" and n["accept"] == "image"),
              do: t

        assert found == [], "#{slug} still draws #{inspect(found)} – the drop is the photo home"
      end
    end

    test "the platform offers every shape a home, so the drop is actually drawn" do
      for {archetype, slug, _doc} <- shells() do
        assert Archetype.afterwards(archetype) in [:photos, :files],
               "#{slug}: the #{archetype} shape gets no platform drop, and the shell has no gallery either"
      end
    end
  end

  describe "the section the drop lives in" do
    test "there is exactly one, and it reads as memories" do
      for {archetype, slug, doc} <- shells() do
        sections = memories_sections(doc)
        assert length(sections) == 1, "#{slug} (#{archetype}) has #{length(sections)} memories sections"

        [s] = sections
        assert s["type"] == "Section"
        assert is_binary(s["title"]) and s["title"] != ""
      end
    end

    # COMPONENT-CONTRACT-PLAN §1 (Sep 24 2026): each page is its own screen.
    # The drop's section lives on the Memories page (the screen "after") and
    # nowhere on the Plans page. There is no day page, no stand-in line, no
    # ranking and no placement any more.
    test "it is on the Memories page, and not on the Plans page" do
      for {_archetype, slug, doc} <- shells() do
        ast = Templates.materialize_ast(doc["ast"])
        plans = Autogenesis.EventPages.screen_for(ast, "before")
        assert Autogenesis.EventPages.screen_for(ast, "after") == "after", slug

        roles = SectionRole.classify(ast)
        memories_on = fn screen -> Enum.filter(ast["screens"][screen]["children"], &(roles[&1["nid"]] == "memories")) end

        assert [_] = memories_on.("after"), "#{slug}: the Memories page has no memories section"
        assert memories_on.(plans) == [], "#{slug}: the Plans page still carries the memories section"
      end
    end

    # COMPONENT-CONTRACT-PLAN §5: the drop is a block the page places, in the
    # memories section under its own words – so it has a look the host picks.
    test "the photo drop is placed as a block, under the section's own words" do
      for {_archetype, slug, doc} <- shells() do
        [s] = memories_sections(doc)
        kids = s["children"]
        at = Enum.find_index(kids, &(&1["type"] == "PhotoDrop"))
        assert at, "#{slug}: no PhotoDrop in the memories section"
        assert Enum.all?(Enum.take(kids, at), &(&1["type"] in ~w(Text Heading Overline))), slug
      end
    end

    test "the Memories page carries no answer and no countdown" do
      for {_archetype, slug, doc} <- shells() do
        text = Jason.encode!(doc["ast"]["screens"]["after"])
        refute text =~ ~s|"type":"Rsvp"|, slug
        refute text =~ ~s|"type":"Countdown"|, slug
      end
    end

    test "no shell carries the retired phase prop or a placement" do
      for {_archetype, slug, doc} <- shells() do
        text = Jason.encode!(doc["ast"])
        refute text =~ ~s|"phase":|, slug
        refute text =~ ~s|"placement":|, slug
      end
    end
  end

  describe "the shelf – the files an occasion keeps" do
    test "it is drawn in the memories section" do
      for {archetype, slug, doc} <- shells() do
        [s] = memories_sections(doc)
        types = s |> PagePhase.types_in() |> MapSet.to_list()

        assert "AttachmentList" in types,
               "#{slug} (#{archetype}) has nowhere for a file – a decision leaves the thing decided on, " <>
                 "a drive leaves receipts, and neither is a photograph"
      end
    end

    test "and a guest can add to it" do
      for {_archetype, slug, doc} <- shells() do
        acts = get_in(doc, ["ast", "actions"]) || %{}

        adders =
          for {id, a} <- acts, is_map(a), a["open_to"] == "everyone", writes_shelf?(a), do: id

        assert adders != [], "#{slug} has no guest-writable way onto its shelf"
      end
    end

    test "and the page loads it, or the shelf is empty forever" do
      for {_archetype, slug, doc} <- shells() do
        mount = get_in(doc, ["ast", "on_mount"]) || []
        acts = get_in(doc, ["ast", "actions"]) || %{}

        assert Enum.any?(mount, fn id ->
                 a = acts[id]
                 is_map(a) and a["type"] == "collection_query" and a["collection"] == "shelf"
               end),
               "#{slug} never loads its shelf on mount"
      end
    end
  end

  describe "six shells, not one shell six times" do
    test "no two afterlives wear the same title" do
      titles = for {_a, _s, doc} <- shells(), [s] = memories_sections(doc), do: s["title"]
      assert length(Enum.uniq(titles)) == length(titles), "two shells share an afterlife title: #{inspect(titles)}"
    end

    test "and each says its own thing about what it keeps" do
      # With the photographs the platform's, what is shaped to the occasion is
      # the words: the section's introduction and what its shelf asks for.
      words =
        for {_a, _s, doc} <- shells(), [s] = memories_sections(doc) do
          s
          |> nodes()
          |> Enum.flat_map(fn n -> [n["content"], get_in(n, ["empty", "subtitle"]), n["placeholder"]] end)
          |> Enum.filter(&is_binary/1)
          |> Enum.sort()
        end

      assert length(Enum.uniq(words)) == length(words), "two shells keep the same words: #{inspect(words)}"
    end
  end

  defp writes_shelf?(%{"type" => "collection_insert", "collection" => "shelf"}), do: true
  defp writes_shelf?(%{"steps" => steps}) when is_list(steps), do: Enum.any?(steps, &writes_shelf?/1)
  defp writes_shelf?(_), do: false
end
