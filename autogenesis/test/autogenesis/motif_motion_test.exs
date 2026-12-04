defmodule Autogenesis.MotifMotionTest do
  use ExUnit.Case, async: true

  alias Autogenesis.Motif
  alias Autogenesis.Motif.Bank

  # MOTION-PLAN §11 — HOW a drawing moves is a property of the DRAWING, declared
  # on the bank entry and carried through `Motif.parse/1`'s whitelist. WHETHER
  # an event runs it is `theme.motion`, and that is the client's business.
  #
  # The page ground is deliberately not in this vocabulary: it is composed by
  # `Autogenesis.Ground`, not by the drawing, so it is not the drawing's to
  # declare. `motif_test.exs` covers everything else about a spec.

  defp spec_with(motion) do
    raw = %{
      "id" => "test-motion",
      "layers" => [
        %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 120, "h" => 120}, "svg" => "<g><circle cx=\"10\" cy=\"10\" r=\"4\" fill=\"accent\"/></g>"},
        %{"role" => "figure", "kind" => "scale", "box" => %{"w" => 100, "h" => 100}, "svg" => "<g><circle cx=\"50\" cy=\"50\" r=\"30\" fill=\"accent\"/></g>"}
      ]
    }

    raw = if motion, do: Map.put(raw, "motion", motion), else: raw
    {:ok, spec} = Motif.parse(raw)
    spec
  end

  # ARTWORK-PLAN §9. This is the check that was missing the day nine of
  # eighteen heroes in one tranche shipped as a BROKEN-IMAGE ICON: the
  # authoring script's ghost helper appended a second `fill-opacity` beside
  # the one already on the element, which is not valid XML — and every check
  # that ran before the render passed, because `svg_for/5` returns a string
  # whether or not a client can parse it.
  #
  # No XML parser: `:xmerl` is OTP's, not Elixir's, and a test that depends on
  # a module this project does not otherwise use is a test that fails for the
  # wrong reason one day. The defect itself is a two-line scan — inside one
  # tag, the same attribute name twice — and the scan is proved against a
  # known-bad string in the test below it rather than trusted.
  defp duplicate_attributes(svg) do
    ~r/<[a-zA-Z][^>]*>/
    |> Regex.scan(svg)
    |> Enum.flat_map(fn [tag] ->
      names = ~r/\s([a-zA-Z-]+)=/ |> Regex.scan(tag) |> Enum.map(fn [_, n] -> n end)
      names -- Enum.uniq(names)
    end)
    |> Enum.uniq()
  end

  describe "a motif declares how its own figure moves" do
    test "no declaration is the ordinary case and stays nil" do
      assert spec_with(nil)["motion"] == nil
    end

    test "a declared effect survives, with its seconds and count" do
      spec = spec_with(%{"effect" => "fall", "seconds" => 16, "count" => 5})

      assert spec["motion"] == %{"effect" => "fall", "seconds" => 16.0, "count" => 5}
    end

    test "an unknown kind is DROPPED, not guessed" do
      assert spec_with(%{"effect" => "explode", "seconds" => 16})["motion"] == nil
      assert spec_with(%{"seconds" => 16, "count" => 3})["motion"] == nil
      assert spec_with(%{})["motion"] == nil
    end

    test "seconds and count are clamped, so a declaration cannot strobe or swarm" do
      fast = spec_with(%{"effect" => "fall", "seconds" => 0.2, "count" => 400})
      slow = spec_with(%{"effect" => "float", "seconds" => 9000, "count" => 0})

      assert fast["motion"]["seconds"] == 6.0
      assert fast["motion"]["count"] == Motif.max_effect_count()
      assert slow["motion"]["seconds"] == 90.0
      assert slow["motion"]["count"] == 1
    end

    test "the page ground is not in this vocabulary - it is not the drawing's to declare" do
      spec = spec_with(%{"effect" => "fall", "ground" => "drift"})

      refute Map.has_key?(spec["motion"], "ground")
      refute function_exported?(Motif, :ground_kinds, 0)
    end
  end

  describe "the effect surface" do
    test "is the figure alone, at the weight the legibility guarantee allows" do
      spec = spec_with(%{"effect" => "fall"})
      svg = Motif.svg_for(spec, :effect, 200, 200, "ground")

      assert is_binary(svg)
      # ONE group: the figure. The ground tile would be dozens.
      assert length(Regex.scan(~r/<g /, svg)) == 1
      # Well above the background's 0.10 clamp - an effect object is meant to be
      # looked at - and well below full, because it drifts BEHIND the event's
      # body copy rather than away from it. `ground_test.exs` holds the number
      # itself against WCAG AA on every vibe; this only pins that the effect
      # surface is neither the background nor unclamped.
      assert Motif.effect_weight() > 0.10 and Motif.effect_weight() < 1.0
      refute svg =~ ~s|opacity="0.1"|
    end

    test "a motif with no figure has no effect surface rather than an empty one" do
      raw = %{
        "id" => "ground-only",
        "layers" => [
          %{"role" => "ground", "kind" => "tile", "box" => %{"w" => 120, "h" => 120}, "svg" => "<g><circle cx=\"10\" cy=\"10\" r=\"4\" fill=\"accent\"/></g>"}
        ]
      }

      {:ok, spec} = Motif.parse(raw)
      assert Motif.svg_for(spec, :effect, 200, 200, "ground") == nil
    end
  end

  describe "the corpus" do
    # The bank RAISES at compile time on a motion that parses to nothing, which
    # is the real guard. This is the same claim asserted where a person reading
    # a failure will see it, and it catches a future entry the day somebody
    # removes that guard.
    test "every declared motion in the bank is a motion the platform implements" do
      for spec <- Bank.shortlist(%{prompt: "", title: ""}, 99) do
        case spec["motion"] do
          nil ->
            :ok

          m ->
            assert m["effect"] in Motif.effect_kinds(),
                   "#{spec["id"]} declares #{inspect(m["effect"])}, which no renderer implements"

            assert m["count"] >= 1 and m["count"] <= Motif.max_effect_count()
            assert m["seconds"] >= 6.0 and m["seconds"] <= 90.0
        end
      end
    end

    test "every entry carries all three layers - the picker's and the hero's" do
      # The compile-time guard in `Bank` is the real one; this is the same claim
      # where a person reading a failure will see it. `figure` is the picker
      # tile's geometry and `figure_wide` is the hero band's, and an entry
      # missing the second cover-fits its square figure into a 10:3 box and
      # magnifies it about four times - which is how tranche 2 shipped eight
      # entries without one before a render caught it.
      for spec <- Bank.shortlist(%{prompt: "", title: ""}, 99) do
        roles = Enum.map(spec["layers"], & &1["role"])

        assert "ground" in roles, "#{spec["id"]} has no ground"
        assert "figure" in roles, "#{spec["id"]} has no figure - the picker tile is a card render"
        assert "figure_wide" in roles, "#{spec["id"]} has no figure_wide - the hero band composes at 10:3"
      end
    end

    test "no two entries claim the same keyword twice over" do
      # A shared keyword is not fatal, it is a COIN FLIP: two motifs score alike
      # and the tiebreak decides, which is a hash standing in for a judgement.
      # `housewarming` is the one the corpus has carried since tranche 1.
      counts =
        Bank.shortlist(%{prompt: "", title: ""}, 99)
        |> Enum.flat_map(&(&1["keywords"] || []))
        |> Enum.frequencies()
        |> Enum.filter(fn {_k, n} -> n > 1 end)
        |> Enum.map(&elem(&1, 0))
        |> Enum.sort()

      assert counts == [] or counts == ["housewarming"],
             "new keyword collisions: #{inspect(counts)} - each one is a coin flip between two motifs"
    end

    test "the scan for a duplicate attribute actually bites" do
      # The negative control. Without it this is a test that passes on an empty
      # regex as happily as on a clean corpus.
      bad = ~s|<g><rect fill="red" fill-opacity="0.5" fill-opacity="0.2"/></g>|

      assert duplicate_attributes(bad) == ["fill-opacity"]
      assert duplicate_attributes(~s|<g><rect fill="red" fill-opacity="0.5"/></g>|) == []
    end

    test "every surface a client has to parse is well-formed" do
      for spec <- Bank.shortlist(%{prompt: "", title: ""}, 99),
          surface <- [:background, :hero, :card, :effect],
          svg = Motif.svg_for(spec, surface, 400, 400, "subject"),
          is_binary(svg) do
        assert duplicate_attributes(svg) == [],
               "#{spec["id"]} #{surface} repeats #{inspect(duplicate_attributes(svg))} " <>
                 "inside one tag — flutter_svg gets a document it cannot parse"
      end
    end

    test "an entry that declares a motion also has a figure to move" do
      # Enforced at compile time for every entry, but a motion without a figure
      # is the specific way this pass could break it: the effect surface draws
      # `figure` and nothing else.
      for spec <- Bank.shortlist(%{prompt: "", title: ""}, 99), spec["motion"] do
        assert Motif.svg_for(spec, :effect, 200, 200, "ground"),
               "#{spec["id"]} declares a motion and composes no effect surface"
      end
    end
  end
end
