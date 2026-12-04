defmodule Autogenesis.SetupFactsTest do
  @moduledoc """
  CREATE-PLAN §1 — the one table of an event's setup facts.

  DB-FREE ON PURPOSE. `SetupFacts` reads a build the way `ShareCopy` does — as
  a plain map of platform-owned columns — so every case here is a fixture and
  a call, and the whole file runs in milliseconds. Nothing it asks about needs
  a row to exist.

  THE RULE THE WHOLE FILE IS ABOUT: `wanted/1` decides what an event of this
  shape is asked, and `missing/1` decides what the desk chases. Getting the
  second one wrong is how a desk becomes noise a host learns to ignore, which
  is the failure `details_row` was written to avoid in the first place.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.SetupFacts

  defp build(attrs \\ %{}) do
    Map.merge(
      %{
        id: 1,
        lifecycle: nil,
        lifecycle_param: nil,
        archetype: nil,
        channel: nil,
        join_url: nil,
        location: nil,
        start_time: nil,
        end_time: nil,
        cost_per_person: nil,
        cost_currency: nil,
        capacity: nil,
        visibility: "link",
        retro: false,
        next_date: nil
      },
      attrs
    )
  end

  defp fact(b, key), do: Enum.find(SetupFacts.facts(b), &(&1["key"] == key))
  defp row(b, key), do: Enum.find(SetupFacts.form(b), &(&1["key"] == key))

  describe "the wait screen's form" do
    test "carries every fact grouped when / where / who, in reading order" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-10-03", start_time: "19:00"})
      form = SetupFacts.form(b)

      assert Enum.map(form, & &1["group"]) |> Enum.dedup() == ~w(when where who)

      assert Enum.map(form, & &1["key"]) ==
               ~w(when last_day time rsvp_by channel place address setting audience plus_ones capacity cost cohosts)
    end

    test "opens filled in with what the row already says" do
      b =
        build(%{
          location: %{"name" => "Sam's", "address" => "42 Elm St"},
          plus_ones_max: 0,
          setting: "outdoor",
          channel: "in_person",
          rsvp_deadline: "2026-10-01",
          lifecycle: "dated",
          lifecycle_param: "2026-10-03"
        })

      assert row(b, "address")["value"] == "42 Elm St"
      assert row(b, "plus_ones")["label"] == "No plus-ones"
      assert row(b, "setting")["label"] == "Outdoors"
      assert row(b, "channel")["label"] == "In person"
      assert row(b, "rsvp_by")["value"] == "2026-10-01"
    end

    test "a repeat is asked when it ends and never for an RSVP deadline" do
      b = build(%{lifecycle: "recurring", lifecycle_param: "weekly:wed"})
      keys = Enum.map(SetupFacts.form(b), & &1["key"])
      assert "series_end" in keys
      refute "rsvp_by" in keys
    end

    # MULTIDAY-PLAN: a dated event gets its own "Last day" row, a repeat keeps
    # "Runs until", and they are never both on one form – the same column
    # read two ways.
    test "a dated event is offered a last day, and never the series end" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-10-03"})
      keys = Enum.map(SetupFacts.form(b), & &1["key"])

      assert "last_day" in keys
      refute "series_end" in keys

      last = row(b, "last_day")
      assert last["name"] == "Last day"
      assert last["kind"] == "date"
      assert last["value"] == nil
      assert last["prompt"] == "One day"
      # It sits under the day it ends.
      assert Enum.drop_while(keys, &(&1 != "when")) |> Enum.at(1) == "last_day"
    end

    test "a several-day event reads its last day and its length back" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-10-02", lifecycle_end: "2026-10-04"})
      last = row(b, "last_day")

      assert last["value"] == "2026-10-04"
      assert last["label"] =~ "3 days"
    end

    test "an end the changeset would never keep does not read as a span" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-10-04", lifecycle_end: "2026-10-02"})
      assert row(b, "last_day")["value"] == nil
    end

    test "a repeat, an undated event and a group-picks day get no Last day row" do
      for attrs <- [
            %{lifecycle: "recurring", lifecycle_param: "weekly:wed"},
            %{lifecycle: "dated", lifecycle_param: nil},
            %{lifecycle: "tbd", lifecycle_param: nil}
          ] do
        refute row(build(attrs), "last_day"), "#{inspect(attrs)} was offered a last day"
      end
    end

    test "the Last day row is never chased" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-10-03"})
      refute "last_day" in SetupFacts.missing(b)
    end

    test "an online event is asked for no street, and the extra rows are never chased" do
      b = build(%{channel: "virtual"})
      keys = Enum.map(SetupFacts.form(b), & &1["key"])
      refute "address" in keys
      refute "setting" in keys
      assert SetupFacts.missing(b) -- ~w(when time link) == []
    end

    test "a place the group is voting on reads as answered, and asks for no address" do
      b = build(%{place_vote: true})
      assert fact(b, "place")["label"] == "The group picks"
      refute "place" in SetupFacts.missing(b)
      refute row(b, "address")
    end
  end
  defp label(b, key), do: fact(b, key) && fact(b, key)["label"]
  defp value(b, key), do: fact(b, key) && fact(b, key)["value"]

  describe "what an event of this shape is asked" do
    test "a bare gathering is asked for a day and a place, and nothing else is chased" do
      b = build()

      assert SetupFacts.wanted(b) == ~w(when place cost capacity audience)
      assert SetupFacts.missing(b) == ~w(when place)
    end

    # Read `drive` until that shape went (UX-AUDIT-9, Sep 20 2026).
    # `decision` is the remaining shape that gathers nobody — there is no day
    # yet to be anywhere on.
    test "a decision gathers nobody, so it is asked for neither a place nor a link" do
      b = build(%{archetype: "decision"})

      assert SetupFacts.wanted(b) == ~w(when audience)
      assert SetupFacts.missing(b) == ~w(when)
    end

    test "a virtual event is asked for the link instead of the street" do
      b = build(%{channel: "virtual", lifecycle: "dated", lifecycle_param: "2026-09-19"})

      assert SetupFacts.wanted(b) == ~w(when time link cost capacity audience)
      assert SetupFacts.missing(b) == ~w(time link)
    end

    test "a hybrid event is asked for both" do
      wanted = SetupFacts.wanted(build(%{channel: "hybrid"}))
      assert Enum.filter(wanted, &(&1 in ["place", "link"])) == ~w(place link)
    end

    # PAST-PLAN: a record is a memory of a night that happened. Cost, spots and
    # a start time are questions about attending, and nobody is attending this.
    test "a record is asked only what a record can answer" do
      b = build(%{retro: true, lifecycle: "dated", lifecycle_param: "2026-09-05"})

      assert SetupFacts.wanted(b) == ~w(when place audience)
      assert SetupFacts.missing(b) == ~w(place)
    end
  end

  describe "the shape can BE the answer" do
    test "a tbd event is not missing a day — the group is picking it" do
      b = build(%{lifecycle: "tbd", archetype: "gathering"})

      assert label(b, "when") == "The group picks the day"
      refute "when" in SetupFacts.missing(b)
    end

    # THE `ongoing` CASE WENT WITH THE SHAPE (AFTER-PLAN, Sep 17 2026). What
    # replaces it is the honest opposite: an event with no time shape at all IS
    # missing its day, and must be asked. The old row asserted the reverse for
    # a shape that no longer exists, so keeping it would have pinned a promise
    # nothing can make.
    test "an event with no shape at all is missing its day, and is asked" do
      b = build(%{lifecycle: nil, archetype: "gathering"})

      assert "when" in SetupFacts.missing(b)
    end

    # A START TIME IS A FACT ABOUT A DAY. Asked before there is one, it makes
    # three blanks out of a single honest question.
    test "the time is not asked until there is a day to hang it on" do
      refute "time" in SetupFacts.wanted(build(%{lifecycle: "dated"}))
      assert "time" in SetupFacts.wanted(build(%{lifecycle: "dated", lifecycle_param: "2026-09-19"}))
      refute "time" in SetupFacts.wanted(build(%{lifecycle: "recurring"}))
      assert "time" in SetupFacts.wanted(build(%{lifecycle: "recurring", lifecycle_param: "weekly:thu"}))
    end
  end

  describe "shown, never chased" do
    test "cost and capacity are chips and never concerns" do
      missing = SetupFacts.missing(build())

      refute "cost" in missing
      refute "capacity" in missing
      assert "cost" in SetupFacts.wanted(build())
      assert "capacity" in SetupFacts.wanted(build())
    end

    test "audience always has a value, so it can never be missing" do
      refute "audience" in SetupFacts.missing(build(%{visibility: nil}))
      assert value(build(%{visibility: nil}), "audience") == "link"
    end

    test "and the three are flagged so a client can draw them differently" do
      flagged =
        SetupFacts.facts(build())
        |> Enum.filter(& &1["optional"])
        |> Enum.map(& &1["key"])

      assert flagged == ~w(cost capacity audience)
    end
  end

  describe "the labels, which are the platform's own formatters" do
    test "a day reads the way the invite reads it" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-09-19"})
      assert label(b, "when") == Autogenesis.ShareCopy.day_phrase("2026-09-19")
    end

    test "a cadence reads the way the rail reads it" do
      b = build(%{lifecycle: "recurring", lifecycle_param: "weekly:thu"})
      assert label(b, "when") == Autogenesis.Occurrence.label(b)
    end

    # A `goal` named its deadline ("By Tuesday, Dec 1") or, with none, its
    # target — and that clause went with the shape (UX-AUDIT-9, Sep 20 2026).
    # A row still carrying one reads as a shape with nothing declared, which
    # is what puts "when" back on `missing/1` rather than showing a chip
    # nobody can now edit.
    test "a retired shape names nothing rather than a label nobody can change" do
      b = build(%{lifecycle: "goal", lifecycle_param: "2026-12-01"})
      assert label(b, "when") == nil
      assert "when" in SetupFacts.missing(b)
    end

    test "a time, a cost and a limit" do
      b =
        build(%{
          lifecycle: "dated",
          lifecycle_param: "2026-09-19",
          start_time: "19:00",
          end_time: "21:30",
          cost_per_person: Decimal.new("10.00"),
          cost_currency: "USD",
          capacity: 12
        })

      assert label(b, "time") == "7–9:30 PM"
      assert label(b, "cost") == "$10 a head"
      assert label(b, "capacity") == "12 spots"
    end

    # THE VALUE IS WHAT PREFILLS AN EDITOR, so it is the raw thing a person
    # would type back, not the sentence the label makes of it.
    test "the value is raw where the label is human" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-09-19", start_time: "19:00"})

      assert value(b, "time") == "19:00"
      assert value(b, "when") == "2026-09-19"
      assert value(build(%{cost_per_person: Decimal.new("10.00")}), "cost") == "10"
    end

    test "a free event says so" do
      assert label(build(%{cost_per_person: Decimal.new("0")}), "cost") == "Free"
    end

    # A join URL is 80 characters of query string and a chip is one line.
    test "a link shows its host" do
      b = build(%{channel: "virtual", join_url: "https://us02web.zoom.us/j/8391?pwd=x"})
      assert label(b, "link") == "us02web.zoom.us"
    end
  end

  describe "the audience round-trips in the DECLARED spelling" do
    # The value goes straight back out through `declared_facts/1`, which speaks
    # invite_only/link — not the rung names the column stores.
    test "private is invite_only on the way out" do
      assert value(build(%{visibility: "private"}), "audience") == "invite_only"
      assert label(build(%{visibility: "private"}), "audience") == "Invite-only"
    end

    test "link" do
      assert value(build(%{visibility: "link"}), "audience") == "link"
      assert label(build(%{visibility: "link"}), "audience") == "Anyone with the link"
    end

    test "and every option the client can offer is one the value can be" do
      options = fact(build(), "audience")["options"] |> Enum.map(& &1["value"])

      assert options == ~w(link invite_only)

      for o <- options do
        rung = if o == "invite_only", do: "private", else: o
        assert value(build(%{visibility: rung}), "audience") == o
      end
    end
  end

  describe "a place is a name, not an address" do
    test "the name is the place" do
      assert label(build(%{location: %{"name" => "Sam's place"}}), "place") == "Sam's place"
      refute "place" in SetupFacts.missing(build(%{location: %{"name" => "Sam's place"}}))
    end

    # An address with no name is a direction to somewhere unnamed — the chip
    # has nothing to say, so the fact is still missing.
    test "an address alone is not a place" do
      assert "place" in SetupFacts.missing(build(%{location: %{"address" => "114 Elm St"}}))
    end

    test "nor is a blank one" do
      assert "place" in SetupFacts.missing(build(%{location: %{"name" => ""}}))
    end
  end

  describe "the payload's own shape" do
    test "every fact carries what a client needs to draw and edit it" do
      for f <- SetupFacts.facts(build()) do
        assert is_binary(f["key"])
        assert is_binary(f["name"])
        assert is_binary(f["kind"])
        assert is_binary(f["prompt"])
        assert Map.has_key?(f, "value")
        assert Map.has_key?(f, "label")
      end
    end

    test "an unset fact has no label, so a client can never print a stale one" do
      f = fact(build(), "when")

      assert f["value"] == nil
      assert f["label"] == nil
      assert f["prompt"] == "Add a day"
    end

    # THE SHAPE RIDES THE `when` FACT because the VALUE is only the parameter,
    # and a parameter cannot say which control edits it. A client guessing from
    # the string would open a date picker on "daily", which has no colon in it.
    test "the when fact carries the shape, and nothing else does" do
      for {lifecycle, param} <- [
            {"dated", "2026-09-19"},
            {"recurring", "daily"},
            {"recurring", "weekly:thu"},
            {"tbd", nil},
            {"ongoing", nil},
            {"goal", "500"}
          ] do
        b = build(%{lifecycle: lifecycle, lifecycle_param: param, archetype: "gathering"})
        assert fact(b, "when")["shape"] == lifecycle
      end

      assert fact(build(), "when")["shape"] == nil

      for f <- SetupFacts.facts(build(%{lifecycle: "dated", lifecycle_param: "2026-09-19"})),
          f["key"] != "when" do
        assert f["shape"] == nil, "#{f["key"]} carries a shape and should not"
      end
    end

    test "the keys are in reading order and the table knows all of them" do
      # The name first (owner, Sep 26 2026): it is what the event is called.
      assert SetupFacts.keys() == ~w(name when time place link cost capacity audience)
      assert SetupFacts.wanted(build()) -- SetupFacts.keys() == []
    end
  end
end
