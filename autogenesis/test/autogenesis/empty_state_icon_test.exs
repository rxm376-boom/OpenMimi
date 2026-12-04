defmodule Autogenesis.EmptyStateIconTest do
  @moduledoc """
  The empty-state badge is the first thing every user of every generated app
  sees — the no-demo-data rule guarantees it. These tests pin the two contracts
  that keep it from silently disappearing.

  1. PARITY. EmptyStateValidator injects glyph NAMES. ThemeTokenValidator drops
     any name absent from ComponentReference.@icon_names. If the two drift, the
     platform deletes its own default and the badge vanishes with no error —
     the exact failure class the validator suite exists to prevent, one layer up.

  2. THE EMPTY-SLOT CARVE-OUT. Inside an empty-state slot an unknown glyph falls
     back instead of being deleted, because there the icon keys the whole 84px
     surface. Everywhere else the old drop-it behaviour must survive untouched,
     and an emoji an author chose must survive both.
  """

  use ExUnit.Case, async: true

  alias Autogenesis.{ComponentReference, EmptyStateValidator, ThemeTokenValidator}

  describe "parity with the icon vocabulary" do
    test "every glyph EmptyStateValidator can emit is a known icon name" do
      known = MapSet.new(ComponentReference.icon_names())
      unknown = Enum.reject(EmptyStateValidator.emitted_glyphs(), &MapSet.member?(known, &1))

      assert unknown == [],
             """
             EmptyStateValidator emits glyph names that ComponentReference does not know: \
             #{inspect(unknown)}.

             ThemeTokenValidator.repair_icon/1 will drop these, and the empty-state badge \
             renders nothing at all. Either add the name to @icon_names (and to \
             ast_renderer.dart's _iconData switch) or pick one that already exists.
             """
    end

    test "the default glyph is itself known" do
      assert EmptyStateValidator.default_glyph() in ComponentReference.icon_names()
    end
  end

  describe "source-key inference" do
    test "picks a contextual glyph and a humanized title" do
      for {src, glyph, title} <- [
            {"$state.bookings", "calendar", "No bookings yet"},
            {"$local.cart_items", "cart", "No cart items yet"},
            {"$state.leaderboard", "trophy", "No leaderboard yet"},
            {"$state.expenses", "receipt", "No expenses yet"}
          ] do
        assert %{"icon" => ^glyph, "title" => ^title} =
                 EmptyStateValidator.default_empty_for(src)
      end
    end

    test "falls back for machine keys and unrecognized nouns" do
      assert %{"icon" => "inbox", "title" => "Nothing here yet"} =
               EmptyStateValidator.default_empty_for("$state._c3")

      assert %{"icon" => "inbox"} = EmptyStateValidator.default_empty_for("$state.week_ledger")
    end

    test "reads the LAST path segment, not the root" do
      assert %{"icon" => "calendar"} = EmptyStateValidator.default_empty_for("$state.trip.bookings")
    end
  end

  describe "the injected default survives the repair pipeline" do
    test "an injected empty is not stripped by ThemeTokenValidator" do
      ast = %{
        "ui" => %{
          "type" => "Page",
          "children" => [%{"type" => "List", "data_source" => "$state.bookings", "template" => %{}}]
        }
      }

      node =
        ast
        |> EmptyStateValidator.repair()
        |> ThemeTokenValidator.repair()
        |> get_in(["ui", "children"])
        |> hd()

      assert node["empty"]["icon"] == "calendar"
    end

    test "an author's own empty is never overwritten" do
      ast = %{
        "ui" => %{
          "type" => "List",
          "data_source" => "$state.bookings",
          "empty" => %{"icon" => "star", "title" => "Mine"}
        }
      }

      assert %{"icon" => "star", "title" => "Mine"} =
               EmptyStateValidator.repair(ast)["ui"]["empty"]
    end
  end

  describe "empty-slot icon fallback" do
    test "an invented glyph name in an empty slot falls back rather than vanishing" do
      ast = %{
        "ui" => %{
          "type" => "List",
          "data_source" => "$state.x",
          "empty" => %{"icon" => "gavel", "title" => "None"}
        }
      }

      empty = ThemeTokenValidator.repair(ast)["ui"]["empty"]

      assert Map.has_key?(empty, "icon"), "the badge lost its icon and renders as bare text"
      assert empty["icon"] in ComponentReference.icon_names()
    end

    test "the same invented name on an EmptyState component also falls back" do
      ast = %{"ui" => %{"type" => "EmptyState", "icon" => "gavel", "title" => "None"}}
      assert ThemeTokenValidator.repair(ast)["ui"]["icon"] in ComponentReference.icon_names()
    end

    # REGRESSIONS — the fallback must not leak out of the empty slot.

    test "an invented glyph on an ordinary affordance is still dropped" do
      ast = %{"ui" => %{"type" => "Button", "action_id" => "go", "icon" => "gavel", "label" => "Go"}}
      refute Map.has_key?(ThemeTokenValidator.repair(ast)["ui"], "icon")
    end

    test "an author's emoji in an empty slot is left alone" do
      ast = %{
        "ui" => %{
          "type" => "List",
          "data_source" => "$state.x",
          "empty" => %{"icon" => "🃏", "title" => "None"}
        }
      }

      assert ThemeTokenValidator.repair(ast)["ui"]["empty"]["icon"] == "🃏"
    end

    test "a Timeline item is not mistaken for an empty slot" do
      # Same bare {icon,title,subtitle} shape as an inline empty spec. The walk
      # distinguishes them by KEY, not by shape; if that ever regresses to shape
      # sniffing, every timeline row inherits a wrong glyph instead of none.
      ast = %{
        "ui" => %{
          "type" => "Timeline",
          "items" => [%{"icon" => "gavel", "title" => "T", "subtitle" => "s"}]
        }
      }

      refute Map.has_key?(hd(ThemeTokenValidator.repair(ast)["ui"]["items"]), "icon")
    end
  end

  describe "exemplar templates" do
    # corpus/0, not list_summaries/0 — templates.ex is explicit that a gallery
    # listing silently stops validating anything parked, and a parked template
    # is exactly the one nobody is looking at.
    test "every glyph name in a template empty slot is a known icon" do
      known = MapSet.new(ComponentReference.icon_names())

      offenders =
        Autogenesis.Templates.corpus()
        |> Enum.flat_map(fn t ->
          t["ast"]
          |> empty_icons([])
          |> Enum.filter(&(glyph_name?(&1) and not MapSet.member?(known, &1)))
          |> Enum.map(&{t["slug"], &1})
        end)

      assert offenders == [],
             """
             Templates teach glyph names the platform will delete: #{inspect(offenders)}.

             An exemplar is a system-prompt few-shot, so a dead name here is not one \
             broken app — it is a habit taught to every generation that draws it.
             """
    end
  end

  describe "the template's own app-tile icon" do
    # A DIFFERENT CONTRACT from an AST node's `icon` prop, and the difference is
    # invisible in the JSON. An AST icon goes through _iconData and may be a glyph
    # name; the template's TOP-LEVEL icon is painted as raw text — home_screen.dart
    # `Text(iconStr, fontSize: 36)` and create_app_dialog.dart `Text(t.icon)` — so a
    # glyph name there renders the literal word "book" on the Apps-tab tile.
    #
    # A corpus-wide icon sweep will hit this field unless it is told not to. One
    # did, on 34 templates.
    test "is an emoji, never a glyph name" do
      offenders =
        Autogenesis.Templates.corpus()
        |> Enum.filter(&glyph_name?(&1["icon"]))
        |> Enum.map(&{&1["slug"], &1["icon"]})

      assert offenders == [],
             """
             These templates would render their app-tile icon as literal text:              #{inspect(offenders)}.

             The top-level "icon" is drawn with Text(), not Icon() — it must be an              emoji. Only icons INSIDE the "ast" may be glyph names.
             """
    end
  end

  describe "coverage of the renderer's empty-capable components" do
    # The renderer honours an inline `empty` on 30 builders. This net covered 8,
    # so 22 component types could render a blank rectangle on first open with
    # nothing to catch it — in the one view the no-demo-data rule guarantees
    # every user sees. These pin the widened net and, just as importantly, the
    # cases it must keep refusing.

    test "data views that used to fall through the net now get an empty state" do
      for {type, prop, src, glyph} <- [
            {"Grid", "data_source", "$state.photos", "image"},
            {"Cart", "data_source", "$local.cart", "cart"},
            {"Agenda", "data_source", "$state.sessions", "calendar"},
            {"SlotBoard", "data_source", "$state.slots", "calendar"},
            {"AvailabilityGrid", "data_source", "$state.availability", "calendar"},
            {"StandingsTable", "data_source", "$state.teams", "trophy"},
            {"AttachmentList", "data_source", "$state.files", "folder"},
            {"Carousel", "data_source", "$state.photos", "image"},
            {"Reviews", "data_source", "$state.reviews", "star"},
            {"Waitlist", "data_source", "$state.signups", "people"},
            {"QABox", "data_source", "$state.questions", "question"}
          ] do
        node = EmptyStateValidator.repair(%{"ui" => %{"type" => type, prop => src}})["ui"]

        assert node["empty"]["icon"] == glyph,
               "#{type} got #{inspect(node["empty"])}, wanted glyph #{glyph}"

        assert node["empty"]["title"] not in [nil, ""]
      end
    end

    test "a strong component identity outranks its source key" do
      # "teams" would infer `people`; a standings table is a standings table.
      node =
        EmptyStateValidator.repair(%{
          "ui" => %{"type" => "StandingsTable", "data_source" => "$state.teams"}
        })["ui"]

      assert node["empty"]["icon"] == "trophy"
    end

    test "a layout Grid with children and no data_source is not a data view" do
      node =
        EmptyStateValidator.repair(%{
          "ui" => %{"type" => "Grid", "columns" => 2, "children" => []}
        })["ui"]

      refute Map.has_key?(node, "empty")
    end

    test "an iterator-scoped source is still skipped" do
      node =
        EmptyStateValidator.repair(%{
          "ui" => %{"type" => "Table", "data_source" => "$item.rows"}
        })["ui"]

      refute Map.has_key?(node, "empty")
    end
  end

  describe "the emoji → glyph bridge" do
    # The map covered 101 emoji against 292 glyph names and the gap was not
    # random — the unmapped ones were the common ones. A half-converted row is
    # the most visible incoherence the corpus produces, so these pin the two
    # normalization rules a new entry can silently violate.

    test "every mapped emoji resolves to a real icon name or an intentional emoji" do
      known = MapSet.new(ComponentReference.icon_names())

      bad =
        ThemeTokenValidator.icon_synonyms()
        |> Map.values()
        |> Enum.uniq()
        |> Enum.filter(&(glyph_name?(&1) and not MapSet.member?(known, &1)))

      assert bad == [], "icon synonyms point at unknown glyph names: #{inspect(bad)}"
    end

    test "a stat row of emoji converts completely, not half-way" do
      # The shipped Schoolhouse row: book / pushpin / trophy / clock-face. Three
      # of the four used to be unmapped, which is what produced a full-colour
      # pushpin sitting beside a monochrome trophy.
      icons = ["\u{1F4D5}", "\u{1F4CC}", "\u{1F3C6}", "\u{1F567}"]
      assert ["book", "pin", "trophy", "clock"] == repaired_stat_icons(icons)
    end

    test "every clock face maps to one glyph" do
      faces = Enum.map(0x1F550..0x1F567, &<<&1::utf8>>)
      assert ["clock"] == Enum.uniq(repaired_stat_icons(faces))
    end

    test "skin-tone modifiers normalize before lookup" do
      assert ["walk", "run"] ==
               repaired_stat_icons(["\u{1F6B6}\u{1F3FD}", "\u{1F3C3}\u{1F3FF}"])
    end

    test "an emoji with no glyph counterpart is left alone" do
      kept = ["\u{1F5F3}", "\u{1F9FA}", "\u{1F91D}", "\u{1F9E0}"]
      assert kept == repaired_stat_icons(kept)
    end

    test "a data binding in an icon slot is never rewritten" do
      assert ["$mi.emoji"] == repaired_stat_icons(["$mi.emoji"])
    end
  end

  describe "stat-row tone coherence" do
    alias Autogenesis.StatToneRepair

    defp tones(node) do
      slot = if Map.has_key?(node, "stats"), do: "stats", else: "items"
      Enum.map(StatToneRepair.repair(%{"ui" => node})["ui"][slot], & &1["tone"])
    end

    defp row(items), do: %{"type" => "StatRow", "items" => items}

    test "an all-distinct tone set on neutral labels is stripped" do
      # Riverside: four neutral facts wearing four status colours.
      assert [nil, nil, nil, nil] ==
               tones(
                 row([
                   %{"label" => "Runs on", "tone" => "accent"},
                   %{"label" => "Club miles", "tone" => "info"},
                   %{"label" => "My miles", "tone" => "success"},
                   %{"label" => "My streak", "tone" => "warning"}
                 ])
               )
    end

    test "a genuine status row keeps every tone" do
      assert ["danger", "warning", "success"] ==
               tones(
                 row([
                   %{"label" => "Overdue", "tone" => "danger"},
                   %{"label" => "Due today", "tone" => "warning"},
                   %{"label" => "Done", "tone" => "success"}
                 ])
               )
    end

    test "only the status-bearing item keeps its tone in a mixed row" do
      assert [nil, nil, nil, "warning"] ==
               tones(%{
                 "type" => "StatCluster",
                 "stats" => [
                   %{"label" => "Revenue", "tone" => "success"},
                   %{"label" => "Collected", "tone" => "accent"},
                   %{"label" => "To prep", "tone" => "info"},
                   %{"label" => "Low stock", "tone" => "warning"}
                 ]
               })
    end

    test "a repeated tone is evidence of real categories and is left alone" do
      given = ["danger", "warning", "danger", "info"]

      assert given ==
               tones(row(Enum.map(given, &%{"label" => "x", "tone" => &1})))
    end

    test "fewer than three items is too little signal to act on" do
      assert ["success", "info"] ==
               tones(
                 row([
                   %{"label" => "A", "tone" => "success"},
                   %{"label" => "B", "tone" => "info"}
                 ])
               )
    end

    test "a row with no tones is untouched" do
      assert [nil, nil, nil] == tones(row(Enum.map(1..3, &%{"label" => "s#{&1}"})))
    end
  end

  defp repaired_stat_icons(icons) do
    items = Enum.map(icons, &%{"icon" => &1, "label" => "L", "value" => 1})

    %{"ui" => %{"type" => "StatRow", "items" => items}}
    |> ThemeTokenValidator.repair()
    |> get_in(["ui", "items"])
    |> Enum.map(& &1["icon"])
  end

  defp glyph_name?(s), do: is_binary(s) and Regex.match?(~r/^[a-z_]+$/, s)

  defp empty_icons(node, acc) when is_map(node) do
    acc =
      case node do
        %{"type" => "EmptyState", "icon" => i} -> [i | acc]
        _ -> acc
      end

    acc =
      case node["empty"] do
        %{"icon" => i} -> [i | acc]
        _ -> acc
      end

    node |> Map.values() |> Enum.reduce(acc, &empty_icons/2)
  end

  defp empty_icons(list, acc) when is_list(list), do: Enum.reduce(list, acc, &empty_icons/2)
  defp empty_icons(_other, acc), do: acc
end
