defmodule Autogenesis.PagePhaseTest do
  @moduledoc """
  PHASE-PLAN §1: the page follows the day.

  All pure — no DB. Three things are pinned here, and the last two are the
  ones that keep the feature from being worse than a static page:

    * the page's own phase per archetype (a decision is `before` until it is
      settled, a trip stays `during` for its days);
    * the two guards — nothing folds unless something leads, and the only
      thing a viewer can act on never folds;
    * `phase_layout: "off"` producing an empty map, which is the renderer's
      "change nothing".
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{NodeIdentity, PagePhase, Templates}

  @today ~D[2026-09-03]

  defp build(attrs), do: Map.merge(%{lifecycle: nil, lifecycle_param: nil, archetype: nil, next_date: nil}, attrs)

  defp page(children), do: NodeIdentity.stamp(%{"ui" => %{"type" => "Page", "children" => children}})

  defp section(title, children, extra \\ %{}),
    do: Map.merge(%{"type" => "Section", "title" => title, "children" => children}, extra)

  defp nid_of(ast, title) do
    ast["ui"]["children"]
    |> Enum.find(&(&1["title"] == title))
    |> Map.get("nid")
  end

  # ══ the page's phase ═══════════════════════════════════════════════════════

  describe "for_build/2" do
    test "a dated event runs before → during → after across its own day" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-09-10", archetype: "gathering"})

      assert PagePhase.for_build(b, today: @today) == "before"
      assert PagePhase.for_build(b, today: ~D[2026-09-10]) == "during"
      assert PagePhase.for_build(b, today: ~D[2026-09-11]) == "after"
    end

    # Owner, Oct 9 2026: a 4–6 PM workshop sat in its before page until
    # midnight. Its end time ends it.
    test "a one-day event with an end time is after once that time has passed" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-09-10", archetype: "gathering", start_time: "16:00", end_time: "18:00"})

      assert PagePhase.for_build(b, today: ~D[2026-09-10], now: ~N[2026-09-10 17:59:00]) == "during"
      assert PagePhase.for_build(b, today: ~D[2026-09-10], now: ~N[2026-09-10 18:00:00]) == "after"
      # Asked about a day that is not the clock's, the day answers.
      assert PagePhase.for_build(b, today: ~D[2026-09-10], now: ~N[2026-09-09 23:00:00]) == "during"

      # An 8 PM–1 AM party ends tomorrow: the day maths keep it.
      late = %{b | start_time: "20:00", end_time: "01:00"}
      assert PagePhase.for_build(late, today: ~D[2026-09-10], now: ~N[2026-09-10 23:30:00]) == "during"

      # No end time, no early end.
      assert PagePhase.for_build(%{b | end_time: nil}, today: ~D[2026-09-10], now: ~N[2026-09-10 23:30:00]) == "during"

      # A series' meeting is not the series ending.
      weekly = build(%{lifecycle: "recurring", lifecycle_param: "weekly:thursday", next_date: "2026-09-10", archetype: "series", start_time: "16:00", end_time: "18:00"})
      assert PagePhase.for_build(weekly, today: ~D[2026-09-10], now: ~N[2026-09-10 19:00:00]) == "during"
    end

    test "a recurring event is before its next occurrence and during on it" do
      b = build(%{lifecycle: "recurring", lifecycle_param: "weekly:thursday", archetype: "series"})

      assert PagePhase.for_build(b, today: @today) in ["before", "during"]
      # A moved occurrence is the one the projection reads.
      moved = build(%{lifecycle: "recurring", lifecycle_param: "weekly:thursday", next_date: "2026-09-05", archetype: "series"})
      assert PagePhase.for_build(moved, today: @today) == "before"
      assert PagePhase.for_build(moved, today: ~D[2026-09-05]) == "during"
    end

    test "a log has no before and no after — it just runs" do
      b = build(%{lifecycle: "ongoing", archetype: "log"})
      assert PagePhase.for_build(b, today: @today) == "during"
      assert PagePhase.for_build(b, today: ~D[2030-01-01]) == "during"
    end

    test "an ongoing event with no declared archetype still reads as a log" do
      assert PagePhase.for_build(build(%{lifecycle: "ongoing"}), today: @today) == "during"
    end

    test "a decision is before until the poll locks a date in" do
      tbd = build(%{lifecycle: "tbd", archetype: "decision"})
      assert PagePhase.for_build(tbd, today: @today) == "before"

      # set_lifecycle on lock-in: the same page, now dated.
      locked = build(%{lifecycle: "dated", lifecycle_param: "2026-09-03", archetype: "decision"})
      assert PagePhase.for_build(locked, today: @today) == "during"
    end

    # A FUNDRAISER RUNS THE DATED ARC LIKE EVERY OTHER OCCASION (UX-AUDIT-9,
    # Sep 20 2026). The two tests that were here read a `drive`: one held it
    # `before` up to its deadline and turned it on the `met?:` option, the
    # other pinned a deadline-less one to `before` at 2030 and CALLED THAT
    # CORRECT. The second is why the shape went — a page that is permanently
    # pre-event has no after, so it never gets a wrap and never reaches the
    # memory gallery, which is half of what an event is for.
    test "an amount outcome does not change the phase — the day does" do
      b =
        build(%{
          lifecycle: "dated",
          lifecycle_param: "2026-09-10",
          archetype: "gathering",
          outcome_kind: "amount",
          outcome_target: "500"
        })

      assert PagePhase.for_build(b, today: @today) == "before"
      # The last push is still a push.
      assert PagePhase.for_build(b, today: ~D[2026-09-10]) == "during"
      assert PagePhase.for_build(b, today: ~D[2026-09-11]) == "after"
    end

    test "a trip stays during for its days and turns after at the end" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-09-10", archetype: "trip"})

      assert PagePhase.for_build(b, today: ~D[2026-09-09]) == "before"
      assert PagePhase.for_build(b, today: ~D[2026-09-10], last_day: ~D[2026-09-13]) == "during"
      assert PagePhase.for_build(b, today: ~D[2026-09-13], last_day: ~D[2026-09-13]) == "during"
      assert PagePhase.for_build(b, today: ~D[2026-09-14], last_day: ~D[2026-09-13]) == "after"
    end

    test "never raises on a shape it has never seen" do
      assert PagePhase.for_build(%{}, today: @today) in ["before", "during", "after"]
      assert PagePhase.for_build(nil) == "before"
    end
  end

  # ══ what a section is for ══════════════════════════════════════════════════

  describe "classify/1" do
    test "reads each section from what it contains" do
      ast =
        page([
          %{"type" => "PageHeader", "title" => "Dinner"},
          section("Who's coming", [%{"type" => "Rsvp"}]),
          section("The night", [%{"type" => "Agenda"}]),
          section("Photos", [%{"type" => "PhotoGallery"}]),
          section("Settling up", [%{"type" => "Settlement"}]),
          section("About", [%{"type" => "Text", "content" => "Bring a coat"}])
        ])

      c = PagePhase.classify(ast)

      # ARCHIVE-PLAN §2.1: the node does two jobs. The answering half belongs
      # before; the ROSTER is exactly what somebody opens a finished event for.
      assert c[nid_of(ast, "Who's coming")] == ["after", "before"]
      assert c[nid_of(ast, "The night")] == ["during"]
      assert Enum.sort(c[nid_of(ast, "Photos")]) == ["after", "during"]
      assert c[nid_of(ast, "Settling up")] == ["after"]
      # Anything unrecognised never moves.
      assert Enum.sort(c[nid_of(ast, "About")]) == ["after", "before", "during"]
    end

    test "the bring list is claimed before AND read on the day" do
      ast =
        Map.put(
          page([section("Bring list", [%{"type" => "List", "data_source" => "dishes"}])]),
          "claims",
          %{"source" => "dishes", "holder" => "claimed_by"}
        )

      assert Enum.sort(PagePhase.classify(ast)[nid_of(ast, "Bring list")]) == ["before", "during"]
    end

    # WALK-LOG journey 6: the gathering shell draws its bring list through a
    # derived key and its claims from the `via` list, both as "$state." bindings
    # – all three read as "always", so the day after it still led with
    # "Still needed 4".
    test "the bring list read through a derived key, a binding or its claims list is still the bring list" do
      ast =
        page([
          section("What we still need", [%{"type" => "List", "data_source" => "$state.items_flagged"}]),
          section("Who's bringing what", [%{"type" => "List", "data_source" => "$state.brings"}]),
          section("Tally", [%{"type" => "StatRow", "items" => [%{"value" => "$state.still_need_total"}]}]),
          section("About", [%{"type" => "List", "data_source" => "$state.notes"}])
        ])
        |> Map.put("claims", %{"source" => "items", "item" => "label", "via" => %{"source" => "brings", "key" => "item_id", "who" => "name"}})
        |> Map.put("derived_keys", %{
          "items_flagged" => %{"from" => "array_lookup_field", "source" => "items", "lookup_source" => "brings_by_item"},
          "brings_by_item" => %{"from" => "array_group_count", "source" => "brings", "key" => "item_id"},
          "still_need_total" => %{"from" => "array_sum", "source" => "items_flagged", "field" => "still_need"},
          "note_count" => %{"from" => "array_count", "source" => "notes"}
        })

      c = PagePhase.classify(ast)

      for title <- ["What we still need", "Who's bringing what", "Tally"],
          do: assert(Enum.sort(c[nid_of(ast, title)]) == ["before", "during"], title)

      # Mirrored: a list that reads nothing of the pointer never moves.
      assert Enum.sort(c[nid_of(ast, "About")]) == ["after", "before", "during"]
    end

    # WALK-LOG journey 6 (owner-ruled note 5): the shell's loose "Edit the
    # list" opens the list's own screen, and stayed on the page after the list
    # had folded away.
    test "a loose button that opens the bring list's screen goes with the bring list" do
      ast =
        %{
          "claims" => %{"source" => "items", "holder" => "claimed_by"},
          "actions" => %{"open_manage" => %{"type" => "navigate", "screen" => "manage"}},
          "screens" => %{
            "home" => %{
              "type" => "Page",
              "children" => [
                %{"type" => "Band", "title" => "Banner", "children" => [%{"type" => "Button", "action_id" => "open_manage"}]},
                %{"type" => "Button", "title" => "Edit the list", "action_id" => "open_manage"},
                %{"type" => "Button", "title" => "Somewhere else", "action_id" => "open_other"}
              ]
            },
            "manage" => %{"type" => "Page", "children" => [%{"type" => "List", "data_source" => "$state.items"}]}
          }
        }
        |> NodeIdentity.stamp()

      home = ast["screens"]["home"]["children"]
      nid = fn title -> Enum.find(home, &(&1["title"] == title))["nid"] end
      c = PagePhase.classify(ast)

      assert Enum.sort(c[nid.("Edit the list")]) == ["before", "during"]
      # The banner holding such a button, and a button going elsewhere, never move.
      assert Enum.sort(c[nid.("Banner")]) == ["after", "before", "during"]
      assert Enum.sort(c[nid.("Somewhere else")]) == ["after", "before", "during"]
    end

    test "the declared agenda's source reads as the day, even without an Agenda block" do
      ast =
        Map.put(
          page([section("Run of show", [%{"type" => "List", "data_source" => "blocks"}])]),
          "agenda",
          %{"source" => "blocks", "at" => "at", "title" => "title"}
        )

      assert PagePhase.classify(ast)[nid_of(ast, "Run of show")] == ["during"]
    end

    test "a declared phase prop wins over the inference" do
      ast = page([section("Who's coming", [%{"type" => "Rsvp"}], %{"phase" => "always"})])
      assert Enum.sort(PagePhase.classify(ast)[nid_of(ast, "Who's coming")]) == ["after", "before", "during"]

      one = page([section("Photos", [%{"type" => "PhotoGallery"}], %{"phase" => "during"})])
      assert PagePhase.classify(one)[nid_of(one, "Photos")] == ["during"]
    end

    test "an off-vocabulary phase falls back to the inference rather than breaking" do
      ast = page([section("Who's coming", [%{"type" => "Rsvp"}], %{"phase" => "someday"})])
      assert PagePhase.classify(ast)[nid_of(ast, "Who's coming")] == ["after", "before"]
    end

    test "an RSVP that draws no list is beforehand and nothing else" do
      # `show_list` defaults to TRUE, so only an explicit false takes the
      # roster back - and that is the one case where there is nothing left to
      # read once the event has happened.
      ast = page([section("Who's coming", [%{"type" => "Rsvp", "show_list" => false}])])
      assert PagePhase.classify(ast)[nid_of(ast, "Who's coming")] == ["before"]
    end

    test "a NextUp is the event's when, read in every phase" do
      # It used to read as on-the-day only, which folded a series' "Next
      # practice" block to the bottom of its page two days out.
      ast =
        page([
          %{"type" => "NextUp", "title" => "Next practice"},
          section("When", [%{"type" => "NextUp"}]),
          section("Who's coming", [%{"type" => "NextUp"}, %{"type" => "Rsvp"}])
        ])

      c = PagePhase.classify(ast)

      assert Enum.sort(c[nid_of(ast, "Next practice")]) == ["after", "before", "during"]
      assert Enum.sort(c[nid_of(ast, "When")]) == ["after", "before", "during"]
      # Beside something more specific, the section still reads as that thing.
      assert c[nid_of(ast, "Who's coming")] == ["after", "before"]
    end

    test "a page with no nids classifies to nothing rather than raising" do
      assert PagePhase.classify(%{"ui" => %{"type" => "Page", "children" => [%{"type" => "Section"}]}}) == %{}
      assert PagePhase.classify(nil) == %{}
    end
  end

  # ══ weights ════════════════════════════════════════════════════════════════

  # COMPONENT-CONTRACT-PLAN §1 (Sep 24 2026): the platform no longer folds,
  # leads or ranks sections when a page is viewed – what used to be tested
  # here as weights/3, section_labels/1 and after_ranks/2. Two pages remain.
  describe "page_for/2 and project/3" do
    test "the day is Before, and After only once it is over" do
      b = %{lifecycle: "dated", lifecycle_param: "2026-09-10"}
      assert PagePhase.page_for(b, today: ~D[2026-09-09]) == "before"
      assert PagePhase.page_for(b, today: ~D[2026-09-10]) == "before"
      assert PagePhase.page_for(b, today: ~D[2026-09-11]) == "after"
    end

    test "a called-off event stays on Plans once its day has gone (UX-AUDIT-12 M6)" do
      b = %{lifecycle: "dated", lifecycle_param: "2026-09-10", cancelled_at: ~U[2026-09-08 12:00:00Z]}
      assert PagePhase.page_for(b, today: ~D[2026-09-11]) == "before"
      assert PagePhase.project(b, nil, today: ~D[2026-09-11]).page == "before"
      # The event's own moment is still over – only the page stays.
      assert PagePhase.project(b, nil, today: ~D[2026-09-11]).phase == "after"
      # Put back on, it turns to Memories like any other.
      assert PagePhase.page_for(%{b | cancelled_at: nil}, today: ~D[2026-09-11]) == "after"
    end

    test "project/3 never raises on a build with no tree" do
      p = PagePhase.project(%{lifecycle: "dated", lifecycle_param: "2026-09-10"}, nil, today: @today)
      assert p.phase == "before"
      assert p.page == "before"
      assert p.host_tabs == ["before", "after"]
      refute Map.has_key?(p, :placements)
    end
  end

  # ══ the corpus ═════════════════════════════════════════════════════════════

  describe "the routable exemplars" do
    test "every routable template classifies and places its blocks on a page without raising" do
      for slug <- Templates.routable_slugs() do
        ast = NodeIdentity.stamp(Templates.get_by_slug(slug)["ast"])
        assert is_map(PagePhase.classify(ast)), slug

        for root <- Autogenesis.AstRoots.roots(ast), %{} = node <- List.wrap(root["children"]) do
          assert Autogenesis.EventPages.page_for_node(ast, node) in ["before", "after"], slug
        end
      end
    end

    test "the potluck's bring list leads both beforehand and on the night" do
      ast = NodeIdentity.stamp(Templates.get_by_slug("potluck")["ast"])
      claims = ast["claims"]["source"]

      nid =
        PagePhase.classify(ast)
        |> Enum.find(fn {_, set} -> Enum.sort(set) == ["before", "during"] end)

      assert claims != nil
      assert nid != nil, "the potluck's declared bring list should read as before + during"
    end
  end
  # ══ ARCHIVE-PLAN: is it over, and what order does the after page read in ═══

  describe "past?/2" do
    test "the one reading of \"the event is over\"" do
      # Published as a predicate so nothing re-derives it: the page ranks its
      # sections by this and `Rsvps.open?/2` stops taking answers by it.
      refute PagePhase.past?(build(%{lifecycle: "dated", lifecycle_param: "2026-09-10"}), @today)
      refute PagePhase.past?(build(%{lifecycle: "dated", lifecycle_param: "2026-09-03"}), @today)
      assert PagePhase.past?(build(%{lifecycle: "dated", lifecycle_param: "2026-09-02"}), @today)
    end

    test "a trip is not over on its first day" do
      # The reason it is not a date comparison. A three-day trip that started
      # yesterday is still happening, and closing its RSVP on day one would be
      # the same bug in a new place.
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-09-02", archetype: "trip"})
      refute PagePhase.past?(b, @today)
      assert PagePhase.past?(b, ~D[2026-09-06])
    end

    test "a page with no date is never over" do
      refute PagePhase.past?(build(%{lifecycle: "ongoing", archetype: "log"}), @today)
      refute PagePhase.past?(build(%{lifecycle: "tbd", archetype: "decision"}), @today)
    end
  end
end
