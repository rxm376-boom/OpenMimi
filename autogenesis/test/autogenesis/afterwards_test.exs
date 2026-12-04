defmodule Autogenesis.AfterwardsTest do
  @moduledoc """
  WHAT AN OCCASION IS ASKED FOR ONCE IT IS OVER.

  Her note: a social night gets "add your photos" and a study group should not
  — pictures nobody was ever going to take. Until this table the manager was
  archetype-blind: `archetype` was read by the page, the outcome, the phases,
  the shape rules, the templates and the serializer, and by none of the
  watchers, Care or the sweeper.

  The parity test is the one that matters. A table keyed by a closed set has
  exactly one failure mode — somebody adds an eighth archetype and this is the
  file nobody remembers.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Archetype, Sandbox}
  alias Autogenesis.Workers.LifecycleSweeper

  describe "the table" do
    test "covers every archetype the platform has, and nothing it does not" do
      declared = Sandbox.Build.valid_archetypes() |> Enum.sort()
      tabled = Archetype.afterwards_table() |> Map.keys() |> Enum.sort()

      assert tabled == declared,
             "the afterwards table has drifted from valid_archetypes/0"
    end

    test "every value is one of the three the sweeper can act on" do
      for {k, v} <- Archetype.afterwards_table() do
        assert v in [:photos, :files, :none], "#{k} carries #{inspect(v)}"
      end
    end

    test "an occasion people were physically at is asked for photos" do
      for a <- ~w(gathering trip day_of), do: assert Archetype.afterwards(a) == :photos
    end

    # AFTER-PLAN §4 (owner, Sep 17 2026). These answered `:none` — "the
    # platform cannot tell a book club from a night out, so it asks for
    # nothing" — which asked whether there was an evening instead of whether
    # anything came out of it. Something always does, and it is rarely a
    # photograph. (`drive` was the third and went with its shape —
    # UX-AUDIT-9, Sep 20 2026.)
    test "and one that leaves something behind besides pictures is asked for files" do
      for a <- ~w(series decision), do: assert Archetype.afterwards(a) == :files
    end

    test "no shape the platform has is asked for nothing any more" do
      # `:none` stays a legal value for the day a shape really means it; it is
      # just not what any of today's five means.
      for a <- Sandbox.Build.valid_archetypes() do
        refute Archetype.afterwards(a) == :none, "#{a} is asked for nothing afterwards"
      end
    end

    test "an unknown archetype behaves exactly as the platform did before the table" do
      # Fail toward the status quo: a table nobody has taught about a new
      # archetype must not silence an event that used to be asked.
      assert Archetype.afterwards(nil) == :photos
      assert Archetype.afterwards("something_new") == :photos
      assert Archetype.afterwards(:gathering) == :photos
    end
  end

  describe "the wrap line" do
    test "says what happened, and no longer carries the ask itself" do
      line = LifecycleSweeper.msg_wrap("Taco Night")

      assert line == "That's a wrap on Taco Night"
      refute line =~ "photo"
    end

    test "house style" do
      refute LifecycleSweeper.msg_wrap("Taco Night") =~ "—"
      refute LifecycleSweeper.msg_wrap("Taco Night") =~ "phone"
    end
  end
end
