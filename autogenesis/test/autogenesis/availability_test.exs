defmodule Autogenesis.AvailabilityTest do
  @moduledoc """
  CROSS-EVENT AVAILABILITY — the shape of what one person already has on.

  These exercise the projection half (`entries_for` through `commitments/2`'s
  own sorting) against Build structs rather than a database, because the
  decisions worth pinning are all about SHAPE: which lifecycles produce a day,
  which produce a weekday, and which are deliberately silent.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Availability
  alias Autogenesis.Sandbox.Build

  @today ~D[2026-09-09]

  defp build(attrs), do: struct(Build, Map.merge(%{id: 1, title: "Something"}, attrs))

  # commitments/2 does the DB read; entries_for is behind it. Reach the pure
  # half the way the module composes it, so the test cannot pass against a
  # shape the real path never builds.
  defp entries(build), do: Availability.entries_for(build, @today, Date.add(@today, 180))

  describe "a dated event" do
    test "is busy on its own day, with the day's weekday" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-11-26", title: "Priya's birthday"})

      assert [%{"date" => "2026-11-26", "dow" => "thu", "repeats" => false} = e] = entries(b)
      # A reason, not an instruction — the difference between "you can't have
      # Thursday" and something a person can weigh.
      assert e["title"] == "Priya's birthday"
    end

    test "a day already gone is not a commitment" do
      assert entries(build(%{lifecycle: "dated", lifecycle_param: "2026-08-01"})) == []
    end

    test "a day past the horizon is not one yet" do
      assert entries(build(%{lifecycle: "dated", lifecycle_param: "2027-09-09"})) == []
    end

    test "a malformed day is dropped, never raised on" do
      assert entries(build(%{lifecycle: "dated", lifecycle_param: "someday"})) == []
      assert entries(build(%{lifecycle: "dated", lifecycle_param: nil})) == []
    end
  end

  describe "a repeating event holds a WEEKDAY, not a date" do
    test "weekly" do
      b = build(%{lifecycle: "recurring", lifecycle_param: "weekly:thu", title: "Book club"})

      # No date on purpose: what collides with "which night do we meet" is the
      # whole series, every week — not one evening of it.
      assert [%{"date" => nil, "dow" => "thu", "repeats" => true}] = entries(b)
    end

    test "biweekly, anchor and all" do
      b = build(%{lifecycle: "recurring", lifecycle_param: "biweekly:fri:2026-09-04"})

      assert [%{"date" => nil, "dow" => "fri", "repeats" => true}] = entries(b)
    end

    test "monthly and yearly land on one day, so they behave like a dated event" do
      monthly = entries(build(%{lifecycle: "recurring", lifecycle_param: "monthly:15"}))
      yearly = entries(build(%{lifecycle: "recurring", lifecycle_param: "yearly:10-19"}))

      assert [%{"date" => "2026-09-15", "repeats" => true}] = monthly
      assert [%{"date" => "2026-10-19", "dow" => "mon", "repeats" => true}] = yearly
    end

    test "DAILY is never a commitment" do
      # Greying every column of every grid on account of one daily habit would
      # make the whole signal worthless, and nobody turns down an invitation
      # for one.
      assert entries(build(%{lifecycle: "recurring", lifecycle_param: "daily"})) == []
    end
  end

  describe "a series that has run its course" do
    # THE FAILURE THIS PINS is silent and permanent: the weekly branch holds a
    # WEEKDAY with no date, so nothing in it can notice that the last meeting
    # has been and gone. A book club that ended in June greyed Thursday on
    # every grid and every date poll that person opened afterwards — and named
    # the event while doing it, on the one instrument whose whole value is
    # that the note is about their own diary.
    test "an ended weekly is not a commitment" do
      b =
        build(%{
          lifecycle: "recurring",
          lifecycle_param: "weekly:thu",
          lifecycle_end: "2026-06-30",
          title: "Book club"
        })

      assert entries(b) == []
    end

    test "a weekly with meetings left still holds its weekday" do
      b =
        build(%{
          lifecycle: "recurring",
          lifecycle_param: "weekly:thu",
          lifecycle_end: "2026-12-31",
          title: "Book club"
        })

      assert [%{"dow" => "thu", "date" => nil, "repeats" => true}] = entries(b)
    end

    test "a monthly past its end contributes nothing" do
      b =
        build(%{
          lifecycle: "recurring",
          lifecycle_param: "monthly:1",
          lifecycle_end: "2026-06-30"
        })

      assert entries(b) == []
    end
  end

  describe "what has no day contributes nothing" do
    test "goal, ongoing and tbd are silent" do
      for l <- ~w(goal ongoing tbd) do
        assert entries(build(%{lifecycle: l, lifecycle_param: "2026-11-26"})) == [],
               "#{l} should carry no commitment"
      end
    end
  end

  describe "the reason" do
    test "an untitled event still says something a person can read" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-11-26", title: "  "})

      assert [%{"title" => "another event"}] = entries(b)
    end
  end

  describe "no key, no read" do
    test "a viewer the platform cannot name has no commitments" do
      assert Availability.commitments(nil) == []
      assert Availability.commitments("") == []
    end
  end
end
