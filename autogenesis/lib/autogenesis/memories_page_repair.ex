defmodule Autogenesis.MemoriesPageRepair do
  @moduledoc """
  EVERY EVENT HAS A MEMORIES PAGE (owner, Sep 25 2026).

  The Memories page is the screen named "after" (`Autogenesis.EventPages`).
  The host's switch for it went on Sep 25, and with it the last reason an
  event could go without one: every event is over one day, and what it shows
  then is the page built for that moment. The doctrine teaches the page and
  every template carries one (`template_corpus_test`); this step is the
  guarantee under both, for a generation or an edit that comes back without
  it. It sits with the other repairs, so a fresh build, Mimi's edits and a
  template clone all pass through it.

  What it adds, to a tree with screens and no "after":

    * the event's own banner – a line, the event's name, the host, the day –
      read from `$context.event`, so it is right whatever the page keeps in
      its state; no answer and no countdown, as on the shells;
    * the memories section. The event's OWN, copied, when the tree already
      built one (a Section with `role: "memories"`, anywhere): it holds the
      occasion's words and whatever the page wired to add to it. A copy, not
      a move – a block lives on one page, and taking it off the screen the
      model put it on would change that screen. Otherwise a new one: the
      event's own gallery when it declares a `memories` pointer (the
      platform's drop is off on those, so a drop would draw nothing), and the
      platform's photo drop when it does not.

  Idempotent: a tree with an "after" screen is left alone, whatever is on it.
  A single-root ("ui") tree is left alone too – `AstPasses.repair_ast_roots`
  turns those into screens before this runs on a generation. An audience fork
  with screens gets its own page, as Draft's `ensure_after_screen` does.
  """

  alias Autogenesis.EventPages

  @doc "Add the Memories page to every surface of `ast` that lacks one."
  def repair(ast) when is_map(ast) do
    pointer = Map.get(ast, "memories")
    ast = repair_surface(ast, pointer)

    case Map.get(ast, "audiences") do
      %{} = forks ->
        forks =
          Map.new(forks, fn
            {tier, %{} = fork} -> {tier, repair_surface(fork, pointer)}
            other -> other
          end)

        Map.put(ast, "audiences", forks)

      _ ->
        ast
    end
  end

  def repair(ast), do: ast

  @doc "Does this surface (the tree, or one audience fork) lack its Memories page?"
  def missing?(surface) when is_map(surface) do
    case Map.get(surface, "screens") do
      %{} = screens when map_size(screens) > 0 -> not EventPages.after?(surface)
      _ -> false
    end
  end

  def missing?(_), do: false

  defp repair_surface(surface, pointer) do
    if missing?(surface) do
      {body, section} = memories_section(surface, pointer)
      # For the generation's funnel row (`AI.Cost`): which body the page got.
      # The generation path resets it at its start; any other caller never
      # reads it.
      Process.put(:gen_memories_page_added, body)
      page = %{"type" => "Page", "children" => [banner(), section]}
      put_in(surface, ["screens", EventPages.after_screen()], page)
    else
      surface
    end
  end

  defp banner do
    %{
      "type" => "Band",
      "background" => "accent",
      "pad_y" => "loose",
      "children" => [
        %{
          "type" => "Flex",
          "direction" => "column",
          "gap" => "snug",
          "align" => "center",
          "children" => [
            %{"type" => "Overline", "align" => "center", "tone" => "neutral", "content" => "How it went"},
            %{
              "type" => "Heading",
              "level" => 1,
              "display" => true,
              "align" => "center",
              "content" => "$context.event.title"
            },
            %{
              "type" => "Text",
              "align" => "center",
              "size" => "sm",
              "tone" => "neutral",
              "content" => "Hosted by $context.owner_name",
              "visible_when" => "$context.owner_name"
            },
            %{
              "type" => "Text",
              "align" => "center",
              "size" => "lg",
              "tone" => "neutral",
              "content" => "$context.event.when",
              "visible_when" => "$context.event.when"
            }
          ]
        }
      ]
    }
  end

  defp memories_section(surface, pointer) do
    case {find_memories_section(surface), pointer} do
      {%{} = section, _} -> {"copied", strip_nids(section)}
      {nil, %{"source" => s}} when is_binary(s) and s != "" -> {"gallery", new_section(pointer)}
      {nil, _} -> {"drop", new_section(nil)}
    end
  end

  # The Plans page first, then every other screen in name order, so the pick
  # is stable from one run to the next.
  defp find_memories_section(surface) do
    screens = Map.get(surface, "screens") || %{}
    plans = EventPages.screen_for(surface, "before")
    order = [plans | screens |> Map.keys() |> Enum.sort() |> List.delete(plans)]

    Enum.find_value(order, fn name -> find_in(Map.get(screens, name)) end)
  end

  defp find_in(%{"type" => "Section", "role" => "memories"} = node), do: node

  defp find_in(%{} = node) do
    case Map.get(node, "children") do
      kids when is_list(kids) -> Enum.find_value(kids, &find_in/1)
      _ -> nil
    end
  end

  defp find_in(_), do: nil

  # A copied block gets its own identity: `NodeIdentity.stamp` runs after
  # this and stamps what has none, and two nodes sharing a nid would make an
  # edit to one land on the other. Every depth, not only `children`: a row
  # template or a Match case is a node too.
  defp strip_nids(%{} = node),
    do: node |> Map.delete("nid") |> Map.new(fn {k, v} -> {k, strip_nids(v)} end)

  defp strip_nids(list) when is_list(list), do: Enum.map(list, &strip_nids/1)
  defp strip_nids(other), do: other

  defp new_section(%{"source" => source}) when is_binary(source) and source != "" do
    %{
      "type" => "Section",
      "title" => "The photos",
      "role" => "memories",
      "children" => [
        %{"type" => "PhotoGallery", "data_source" => "$state.#{source}", "columns" => 3}
      ]
    }
  end

  defp new_section(_) do
    %{
      "type" => "Section",
      "title" => "The photos",
      "role" => "memories",
      "children" => [
        %{"type" => "Text", "tone" => "muted", "content" => "From everyone who came – add yours."},
        %{"type" => "PhotoDrop"}
      ]
    }
  end
end
