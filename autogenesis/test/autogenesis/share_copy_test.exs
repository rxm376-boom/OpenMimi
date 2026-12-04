defmodule Autogenesis.ShareCopyTest do
  @moduledoc """
  GAP-PLAN A — the share artifact. Pure: no DB, no fonts, no resvg. The
  card's facts, the OG description and the invite line all come from
  `Autogenesis.ShareCopy`; the SVG layout is exercised as a string.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ShareCopy
  alias Autogenesis.ShareCard.Svg

  @today ~D[2026-09-02]

  describe "card_facts/3 per time shape" do
    test "dated: the date is the kicker, days-to-go is the chip" do
      facts = ShareCopy.card_facts(%{lifecycle: "dated", lifecycle_param: "2026-09-05"}, "12 going", @today)
      assert facts.kicker == "SAT · SEP 5"
      assert facts.chip == "3 days to go"
      assert facts.pulse == "12 going"
      assert facts.progress == nil
    end

    test "dated: today / tomorrow / past / far read as words, and a datetime param works" do
      chip = fn iso -> ShareCopy.card_facts(%{lifecycle: "dated", lifecycle_param: iso}, nil, @today).chip end
      assert chip.("2026-09-02") == "Today"
      assert chip.("2026-09-03T19:00:00Z") == "Tomorrow"
      assert chip.("2026-08-20") == "Happened"
      assert chip.("2026-11-20") == "11 weeks to go"
      assert chip.("2027-06-01") == "Save the date"
    end

    test "dated with an unparseable date carries no kicker (never a fake date)" do
      facts = ShareCopy.card_facts(%{lifecycle: "dated", lifecycle_param: "soon"}, nil, @today)
      assert facts.kicker == nil and facts.chip == nil
    end

    test "recurring: the cadence line the serializer already computes, plus the next occurrence" do
      facts = ShareCopy.card_facts(%{lifecycle: "recurring", lifecycle_param: "weekly:thu"}, nil, @today)
      assert facts.kicker == "WEEKLY · THU"
      assert facts.chip == "Next: Thu, Sep 3"
    end

    # THE PROGRESS BAR FOLLOWS THE OUTCOME, NOT THE TIME SHAPE (UX-AUDIT-9,
    # Sep 20 2026). These two tests drove it through `lifecycle: "goal"` with
    # the TARGET in lifecycle_param — which is how a fundraiser's bar came to
    # depend on being a shape rather than on having a target. With that shape
    # gone the bar is drawn for any event whose declared outcome is an amount,
    # measured against `outcome_target`, and a dated fundraiser keeps its
    # countdown chip like every other dated event.
    test "an amount outcome draws the bar, against the host's target" do
      fund = %{
        lifecycle: "dated",
        lifecycle_param: "2026-09-12",
        archetype: "gathering",
        outcome_kind: "amount",
        outcome_target: "2000"
      }

      facts = ShareCopy.card_facts(fund, "$640 of $2,000 raised", @today)
      assert facts.progress == {640.0, 2000.0}
      # The chip is the DAY, because a dated event has one.
      assert facts.chip == "10 days to go"
    end

    test "no amount outcome, no bar — whatever the pulse says" do
      plain = %{lifecycle: "dated", lifecycle_param: "2026-09-12", archetype: "gathering"}
      assert ShareCopy.card_facts(plain, "3 of 10 pledges", @today).progress == nil
    end

    test "tbd: the card's own CTA" do
      facts = ShareCopy.card_facts(%{lifecycle: "tbd", lifecycle_param: ""}, nil, @today)
      assert facts.kicker == "PICK A DATE"
      assert facts.chip == "Help pick the date →"
    end

    test "ongoing / unclassified: only the pulse, and a blank pulse is nil" do
      assert ShareCopy.card_facts(%{lifecycle: "ongoing"}, "  ", @today) ==
               %{kicker: nil, chip: nil, pulse: nil, progress: nil}

      assert ShareCopy.card_facts(%{lifecycle: nil}, "4 open", @today).pulse == "4 open"
    end
  end

  describe "description/3 and invite_text/3" do
    # Walk, Sep 22 (owner, Sep 23): a description is FROZEN wherever it lands
    # – a chat's cached preview, a downloaded calendar file – so it never says
    # a live count or a day count, both wrong by the next morning.
    test "descriptions never say app or page, a live count or a day count" do
      for lc <- ["dated", "recurring", "goal", "tbd", "ongoing", nil] do
        param = %{"dated" => "2026-09-05", "recurring" => "weekly:thu", "goal" => "2000"}[lc]
        d = ShareCopy.description(%{lifecycle: lc, lifecycle_param: param}, "12 going", @today)
        refute d =~ ~r/\bapps?\b/i, "#{lc}: #{d}"
        refute d =~ ~r/\bpage\b/i, "#{lc}: #{d}"
        refute d =~ "12 going", "#{lc}: #{d}"
        refute d =~ ~r/days? to go|Tomorrow|Today|Next:/, "#{lc}: #{d}"
      end
    end

    test "lasting/2 keeps what only the host can change, and drops the clock and the counts" do
      dated = %{lifecycle: "dated", lifecycle_param: "2026-09-05"}
      facts = ShareCopy.card_facts(dated, "12 going", @today)
      assert facts.chip != nil and facts.pulse == "12 going"

      kept = ShareCopy.lasting(facts, dated)
      assert kept.kicker == facts.kicker
      assert kept.chip == nil
      assert kept.pulse == nil
      assert kept.progress == nil

      tbd = %{lifecycle: "tbd"}
      assert ShareCopy.lasting(ShareCopy.card_facts(tbd, nil, @today), tbd).chip == "Help pick the date →"
    end

    test "invite text is first-person, per lifecycle, with the host's name" do
      dated = %{lifecycle: "dated", lifecycle_param: "2026-09-05", title: "Friendsgiving", icon: "🦃"}
      assert ShareCopy.invite_text(dated, "Sam", nil) ==
               "You're invited to Friendsgiving 🦃, Sat, Sep 5. Tap in to RSVP and see the plan. – Sam"

      rec = %{lifecycle: "recurring", lifecycle_param: "biweekly:fri", title: "Poker", icon: "hero-cube"}
      assert ShareCopy.invite_text(rec, nil, nil) ==
               "Join Poker, every other Friday. Tap in to see what's next."

      # A `goal` had its own invite line ("Help us get X over the line"), and
      # it went with the shape (UX-AUDIT-9, Sep 20 2026): a fundraiser is a
      # dated event and is invited to like one, on its day.

      tbd = %{lifecycle: "tbd", title: "Book club"}
      assert ShareCopy.invite_text(tbd, "Sam", nil) == "Help pick a date for Book club – tap in and vote. – Sam"
    end

    test "cadence phrases read as sentences" do
      assert ShareCopy.cadence_phrase("daily") == "every day"
      assert ShareCopy.cadence_phrase("weekly:thu") == "every Thursday"
      assert ShareCopy.cadence_phrase("monthly:15") == "monthly on the 15th"
      assert ShareCopy.cadence_phrase("monthly:last") == "on the last day of every month"
      assert ShareCopy.cadence_phrase("yearly:10-19") == "every year on Oct 19"
      assert ShareCopy.cadence_phrase("nonsense") == nil
    end
  end

  describe "Svg.render/1 with event facts" do
    @base %{title: "Friendsgiving", signature: "— mimi", title_family: "Poppins", sig_family: "Dancing Script"}

    test "the legacy card (no facts) is unchanged in shape: sky wash, no chip" do
      svg = Svg.render(@base)
      assert svg =~ ~s|fill="#87CEEB"|
      refute svg =~ "rx=\"27\""
      assert svg =~ "Friendsgiving"
    end

    test "facts draw kicker, chip, pulse and tint the wash with the accent" do
      svg =
        Svg.render(
          Map.merge(@base, %{
            kicker: "SAT · NOV 20",
            chip: "3 days to go",
            pulse: "12 going · 6 spots left",
            accent: "#EA580C"
          })
        )

      assert svg =~ "SAT · NOV 20"
      assert svg =~ "3 days to go"
      assert svg =~ "12 going · 6 spots left"
      # The wash is the accent blended toward white — not the brand sky, not raw accent.
      refute svg =~ ~s|<rect width="1200" height="630" fill="#87CEEB"/>|
      refute svg =~ ~s|<rect width="1200" height="630" fill="#ea580c"/>|
      # VISUAL-PLAN: an EVENT card carries no Mimi wordmark — the point of a
      # shared event is the event. `wordmark: true` (profiles, the generic
      # fallback) still draws it; this assigns map does not pass it.
      refute svg =~ ~s|font-size="40" fill="#2E9BC9"|
      refute svg =~ ">mimi</text>"
      # Chip fill and kicker use the accent.
      assert svg =~ ~s|fill="#ea580c">SAT · NOV 20|
    end

    test "a goal draws a progress bar clamped to the track" do
      svg = Svg.render(Map.merge(@base, %{progress: {3000, 2000}, pulse: "over the top", accent: "#15803D"}))
      # Fill width never exceeds the 520 track.
      assert [_, w] = Regex.run(~r|<rect x="342" y="472" width="([0-9.]+)" height="16" rx="8" fill="#15803d"/>|, svg)
      assert String.to_float(w) <= 520.0
    end

    test "bad accents fall back to brand; hex helpers normalize" do
      assert Svg.valid_hex("#ABC") == "#aabbcc"
      assert Svg.valid_hex("#12345") == nil
      assert Svg.valid_hex("red") == nil
      assert Svg.mix("#000000", "#ffffff", 0.5) == "#808080"
      svg = Svg.render(Map.merge(@base, %{chip: "Today", accent: "javascript:alert(1)"}))
      assert svg =~ ~s|fill="#87CEEB"|
      refute svg =~ "javascript"
    end

    test "text is escaped" do
      svg = Svg.render(Map.merge(@base, %{chip: "<b>&", pulse: "\"q\""}))
      assert svg =~ "&lt;b&gt;&amp;"
      assert svg =~ "&quot;q&quot;"
    end
  end
end
