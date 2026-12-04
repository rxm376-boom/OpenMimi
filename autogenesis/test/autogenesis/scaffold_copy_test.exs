defmodule Autogenesis.ScaffoldCopyTest do
  @moduledoc """
  THE PLATFORM'S OWN WORDS, IN THE EVENT'S LANGUAGE (owner, Sep 20 2026).

  Every other path that writes copy onto a page runs `CopyPass`, which knows
  the event's language. The add-a-block door does not: it splices canned
  English from the catalog straight into the tree, which on a Spanish event is
  the last place English still lands.

  Two things are pinned here, and the second is the one that keeps this alive:

    * the translation happens, and it happens ONLY to words — never to a
      binding, a key, a type or an action name; and
    * THE TABLE COVERS THE CATALOG. The last test walks every template in the
      palette, collects every string this module would look up, and fails on
      anything the Spanish table has never heard of. A template added without
      its translations breaks a test here instead of shipping English into
      somebody's Spanish event — which is the whole answer to "a string table
      silently rots".
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{InsertTemplates, ScaffoldCopy}

  describe "what gets translated" do
    test "a display string in the table" do
      node = %{"type" => "Text", "content" => "Write something here."}
      assert ScaffoldCopy.translate(node, "es")["content"] == "Escribe algo aquí."
    end

    test "an empty state on a DATA-DRIVEN node, which is copy and not a column" do
      # The distinction `walk/2` turns on: this node's `title` names a field,
      # its `empty` names nothing — it is what the block says when it has no
      # rows. Both directions asserted in one place, because getting one right
      # and the other wrong is exactly what happened first.
      node = %{
        "type" => "Agenda",
        "data_source" => "$state.schedule",
        "title" => "title",
        "empty" => %{"title" => "Nothing scheduled yet", "subtitle" => "The plan for the day goes here."}
      }

      out = ScaffoldCopy.translate(node, "es")

      assert out["title"] == "title", "a field selector was translated — the block would read a column that is not there"
      assert out["empty"]["title"] == "Aún no hay nada programado"
      assert out["empty"]["subtitle"] == "Aquí va el plan del día."
    end

    test "nested through children and lists" do
      node = %{
        "type" => "Card",
        "children" => [
          %{"type" => "Heading", "content" => "Questions"},
          %{"type" => "QABox", "placeholder" => "Ask anything…"}
        ]
      }

      out = ScaffoldCopy.translate(node, "es")
      assert [%{"content" => "Preguntas"}, %{"placeholder" => "Pregunta lo que quieras…"}] = out["children"]
    end

    test "state seeds, where a fragment's copy actually lives" do
      # InsertTemplates hoists a fragment's words into fresh `_c*` keys so they
      # are tap-editable, so the seeds are most of the copy and a translation
      # that only walked node props would miss nearly all of it.
      seeds = %{"_c1" => "Headline", "_c2" => "Leave a note…", "_c3" => "Untouched string"}

      assert ScaffoldCopy.translate_seeds(seeds, "es") == %{
               "_c1" => "Titular",
               "_c2" => "Deja una nota…",
               "_c3" => "Untouched string"
             }
    end

    test "but not the DATA a fragment seeds beside its copy" do
      # Seeds carry both. A date, a count and a colour are not words, and the
      # coverage test would otherwise demand a Spanish translation of "0".
      seeds = %{"_c1" => "Headline", "when" => "2027-01-01", "n" => "0", "hue" => "#4F46E5"}
      out = ScaffoldCopy.translate_seeds(seeds, "es")

      assert out["_c1"] == "Titular"
      assert out["when"] == "2027-01-01"
      assert out["n"] == "0"
      assert out["hue"] == "#4F46E5"
      assert ScaffoldCopy.seed_copy(seeds) == ["Headline"]
    end
  end

  describe "what must never be translated" do
    test "a binding is an address, not a sentence" do
      for binding <- ["$state.title", "$item.name | truncate:60", "$context.event.cost"] do
        node = %{"type" => "Text", "content" => binding}
        assert ScaffoldCopy.translate(node, "es")["content"] == binding
      end
    end

    test "keys, types, action names and enum values are structure" do
      node = %{
        "type" => "Button",
        "action_id" => "chip_in",
        "variant" => "primary",
        "tone" => "accent",
        "nid" => "n_1",
        "label" => "Chip in"
      }

      out = ScaffoldCopy.translate(node, "es")

      # Only the one a person reads moved.
      assert out["label"] == "Aporta"
      assert out["type"] == "Button"
      assert out["action_id"] == "chip_in"
      assert out["variant"] == "primary"
      assert out["tone"] == "accent"
      assert out["nid"] == "n_1"
    end

    test "a word that happens to equal a translatable one in a NON-display prop" do
      # "Progress" is in the table, but `action_id` is not a display prop, so
      # the prop list is what saves the page rather than the value's contents.
      node = %{"type" => "Button", "action_id" => "Progress"}
      assert ScaffoldCopy.translate(node, "es")["action_id"] == "Progress"
    end
  end

  describe "when nothing should happen" do
    test "English, nil, blank and an unknown language pass straight through" do
      node = %{"type" => "Text", "content" => "Write something here."}

      for lang <- ["en", nil, "", "kl", 42] do
        assert ScaffoldCopy.translate(node, lang) == node, "#{inspect(lang)} changed the node"
        assert ScaffoldCopy.translate_seeds(%{"_c1" => "Headline"}, lang) == %{"_c1" => "Headline"}
      end
    end

    test "a string the table has never heard of is left in English" do
      # A gap in a table, never a broken page.
      node = %{"type" => "Text", "content" => "Something nobody has translated"}
      assert ScaffoldCopy.translate(node, "es") == node
    end
  end

  describe "the table covers the catalog" do
    test "every string the palette would try to translate has a Spanish answer" do
      empty = Jason.encode!(%{"initial_screen" => "home", "state" => %{}, "actions" => %{}, "screens" => %{}})

      wanted =
        palette_ids()
        |> Enum.flat_map(fn id ->
          case InsertTemplates.materialize_fragment(id, Jason.decode!(empty)) do
            {:ok, node, seeds, _extras} ->
              # Both halves of a fragment: the node's own display props, and
              # the seeds its copy was hoisted into.
              ScaffoldCopy.translatable(node) ++ seed_strings(seeds)

            _ ->
              []
          end
        end)
        |> Enum.uniq()

      table = ScaffoldCopy.table("es")
      missing = Enum.reject(wanted, &Map.has_key?(table, &1))

      assert missing == [],
             """
             These strings ship in a template with no Spanish translation, so
             they would land as English on a Spanish event. Add them to
             `ScaffoldCopy`'s table (or, if they should not be words at all,
             take them out of the template):

             #{Enum.map_join(Enum.sort(missing), "\n", &"  \"#{&1}\" => \"\",")}
             """
    end

    test "and the table has nothing the catalog does not use" do
      # The other direction, so a rename leaves a dead entry rather than a
      # silent orphan: an entry nobody can reach is a translation that stopped
      # matching its English, which reads as "translated" and behaves as not.
      empty = Jason.encode!(%{"initial_screen" => "home", "state" => %{}, "actions" => %{}, "screens" => %{}})

      reachable =
        palette_ids()
        |> Enum.flat_map(fn id ->
          case InsertTemplates.materialize_fragment(id, Jason.decode!(empty)) do
            {:ok, node, seeds, _} -> ScaffoldCopy.translatable(node) ++ seed_strings(seeds)
            _ -> []
          end
        end)
        |> MapSet.new()

      orphans = ScaffoldCopy.table("es") |> Map.keys() |> Enum.reject(&MapSet.member?(reachable, &1))

      assert orphans == [],
             "no template produces these any more, so their translations are dead: #{inspect(Enum.sort(orphans))}"
    end
  end

  # Through the module's own definition, not a second one written here — a
  # test that decides for itself what a word is will eventually demand a
  # Spanish translation of the number zero, which is how this one started.
  defp seed_strings(seeds), do: ScaffoldCopy.seed_copy(seeds)

  # Every id the palette can send: each entry's own, and each of its ready
  # designs (READY DESIGNS, Sep 24 2026). A design is its own recipe, so a
  # walk over entry ids alone would miss its words in one direction and call
  # their translations dead in the other.
  defp palette_ids do
    for t <- InsertTemplates.palette(), id <- [t["id"] | Enum.map(t["designs"] || [], & &1["id"])], uniq: true, do: id
  end
end
