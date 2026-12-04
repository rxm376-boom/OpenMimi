defmodule Autogenesis.MemoriesPageRepairTest do
  @moduledoc """
  EVERY EVENT HAS A MEMORIES PAGE (owner, Sep 25 2026) – the repair that adds
  it to a tree that came back without one.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{AstRepair, EventPages, MemoriesPageRepair}

  defp page(children), do: %{"type" => "Page", "children" => children}

  defp heading(text), do: %{"type" => "Heading", "content" => text}

  defp tree(screens, extra \\ %{}) do
    Map.merge(%{"state" => %{}, "actions" => %{}, "initial_screen" => "home", "screens" => screens}, extra)
  end

  defp types(%{"children" => kids}) when is_list(kids), do: Enum.flat_map(kids, &[&1["type"] | types(&1)])
  defp types(_), do: []

  defp nids(%{} = node),
    do: Enum.flat_map(node, fn {k, v} -> if(k == "nid", do: [v], else: nids(v)) end)

  defp nids(list) when is_list(list), do: Enum.flat_map(list, &nids/1)
  defp nids(_), do: []

  defp memories_section(%{"children" => kids}),
    do: Enum.find(kids, &(&1["type"] == "Section" and &1["role"] == "memories"))

  test "a tree without one gets the event's banner and a section with the platform's drop" do
    out = MemoriesPageRepair.repair(tree(%{"home" => page([heading("Plans")])}))

    assert EventPages.after?(out)
    after_page = out["screens"]["after"]
    assert after_page["type"] == "Page"

    [banner, section] = after_page["children"]
    assert banner["type"] == "Band"
    assert "$context.event.title" in Enum.map(hd(banner["children"])["children"], & &1["content"])
    refute "Rsvp" in types(after_page)
    refute "Countdown" in types(after_page)

    assert section["role"] == "memories"
    assert is_binary(section["title"]) and section["title"] != ""
    assert "PhotoDrop" in types(section)
    assert Process.get(:gen_memories_page_added) == "drop"
  end

  test "the Plans page is left exactly as it was" do
    home = page([heading("Plans")])
    assert MemoriesPageRepair.repair(tree(%{"home" => home}))["screens"]["home"] == home
  end

  test "an event with its own gallery gets that gallery, not a drop that would draw nothing" do
    out =
      tree(%{"home" => page([])}, %{"memories" => %{"source" => "snaps", "media" => "image_url"}})
      |> MemoriesPageRepair.repair()

    section = memories_section(out["screens"]["after"])
    refute "PhotoDrop" in types(section)
    assert [%{"type" => "PhotoGallery", "data_source" => "$state.snaps"}] = section["children"]
    assert Process.get(:gen_memories_page_added) == "gallery"
  end

  test "the event's own memories section is copied, from wherever the model put it" do
    own = %{
      "type" => "Section",
      "nid" => "n-own",
      "role" => "memories",
      "title" => "The table",
      "children" => [%{"type" => "Text", "nid" => "n-text", "content" => "The spread."}]
    }

    out =
      tree(%{"home" => page([heading("Plans")]), "board" => page([own])})
      |> MemoriesPageRepair.repair()

    copied = memories_section(out["screens"]["after"])
    assert copied["title"] == "The table"
    assert [%{"content" => "The spread."}] = copied["children"]
    # A copy with no identity of its own; the original keeps its own.
    assert nids(copied) == []
    assert out["screens"]["board"]["children"] == [own]
    assert Process.get(:gen_memories_page_added) == "copied"
  end

  test "through the whole pipeline, the copy gets ids of its own" do
    own = %{
      "type" => "Section",
      "role" => "memories",
      "title" => "The table",
      "children" => [%{"type" => "Text", "content" => "The spread."}]
    }

    out = AstRepair.repair_all(tree(%{"home" => page([heading("Plans"), own])}))

    original = memories_section(out["screens"]["home"])
    copy = memories_section(out["screens"]["after"])
    assert nids(copy) != []
    assert MapSet.disjoint?(MapSet.new(nids(original)), MapSet.new(nids(copy)))
  end

  test "a tree that has one is left alone, whatever is on it" do
    t = tree(%{"home" => page([]), "after" => page([])})
    Process.delete(:gen_memories_page_added)
    assert MemoriesPageRepair.repair(t) == t
    assert Process.get(:gen_memories_page_added) == nil
  end

  test "idempotent through the whole pipeline" do
    once = AstRepair.repair_all(tree(%{"home" => page([heading("Plans")])}))
    assert EventPages.after?(once)
    assert AstRepair.repair_all(once) == once
  end

  test "a single-root tree is left for the root repair" do
    t = %{"state" => %{}, "actions" => %{}, "ui" => page([])}
    assert MemoriesPageRepair.repair(t) == t
  end

  test "an audience fork with screens gets its own Memories page" do
    fork = %{"initial_screen" => "home", "screens" => %{"home" => page([heading("Outside")])}}
    out = MemoriesPageRepair.repair(tree(%{"home" => page([]), "after" => page([])}, %{"audiences" => %{"external" => fork}}))

    assert EventPages.after?(out["audiences"]["external"])
    assert out["screens"]["after"] == page([])
  end
end
