defmodule Autogenesis.DecideTogetherTest do
  @moduledoc """
  "Let guests pick" is not a time shape. It is a missing PARAMETER, and it can
  be missing from more than one shape: "we're doing this on a day, the group
  picks which" and "we're doing this weekly, the group picks which night" are
  the same sentence about two different shapes, and the platform could only
  say the first.

  So `tbd` stays the lifecycle — fifty-odd behaviours key on it, from the
  rail carrying the event off the date spine to there being no .ics — and
  its PARAM names the shape it is on its way to becoming. That settles the one
  thing the platform needs from it: WHICH INSTRUMENT the page owes. A DatePoll
  settles a day; an AvailabilityGrid settles a repeating slot. Both locks
  already existed and neither was ever gated on the lifecycle, so this names
  an arrangement the engine could already do.

  AND THE GATE THAT ENFORCES IT HAD NEVER FIRED. `:gen_lifecycle` is stashed
  as a {lifecycle, param} TUPLE at both write points, and `lifecycle_gate/2`
  compared it to the bare string "tbd" — false for every input there has ever
  been. The DatePoll guarantee shipped, was tested against the VALIDATOR
  rather than against the gate, and did nothing on the live route. The last
  test here reads the source so it cannot come back.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Archetype, CapabilityCards, Sandbox}
  alias Autogenesis.Sandbox.Build

  # Helpers live at MODULE level: ExUnit refuses a def inside a describe, and
  # a 4-space one hides from a scan looking for the 2-space kind.
  defp errors_on(lifecycle, param) do
    %Sandbox.Build{}
    |> Build.lifecycle_changeset(%{lifecycle: lifecycle, lifecycle_param: param})
    |> Map.get(:errors)
    |> Keyword.keys()
  end

  defp ai_source, do: Autogenesis.SourceText.read!(Path.join(["lib", "autogenesis", "ai.ex"]))

  describe "what a tbd event is deciding toward" do
    test "no param means a day, which is what every tbd event meant before this" do
      assert Build.tbd_target(%{}) == "dated"
      assert Build.tbd_target(%{lifecycle_param: nil}) == "dated"
      assert Build.tbd_target(%{lifecycle_param: ""}) == "dated"
    end

    test "a recurring target reads through" do
      assert Build.tbd_target(%{lifecycle_param: "recurring"}) == "recurring"
    end

    test "anything else falls back rather than inventing a third shape" do
      # A synthetic build (two of the three watcher paths hand one over) and a
      # stale cadence both land here, and both must read as the default.
      assert Build.tbd_target(%{lifecycle_param: "weekly:mon"}) == "dated"
    end
  end

  describe "a declared shape settled against the parameter it came with" do
    # The create sheet asks TWO questions and a host can answer one. Picking
    # "repeats" and no weekday used to write a recurring event with no cadence:
    # nothing for Occurrence to project, so no row on the river, and the rail
    # docked it under TODAY beside the standing pages. Reported from a cloned
    # band-practice that read as happening today.

    test "a cadence-less recurring becomes a tbd heading for recurring" do
      assert Build.settle_declaration("recurring", nil) == {"tbd", "recurring"}
      assert Build.settle_declaration("recurring", "") == {"tbd", "recurring"}
    end

    test "a malformed cadence settles the same way as none" do
      # `declared_lifecycle_param/1` already drops one at the channel, so this
      # is the second reader holding the same line rather than trusting it.
      assert Build.settle_declaration("recurring", "whenever") == {"tbd", "recurring"}
    end

    test "a real cadence is written exactly as declared" do
      assert Build.settle_declaration("recurring", "weekly:thu") == {"recurring", "weekly:thu"}
    end

    test "the settled pair survives the changeset it is written through" do
      # Testing the helper is not testing the composition: the point of the
      # conversion is a row that WRITES, and "tbd"/"recurring" has to clear
      # the closed-vocabulary check above to be one.
      {lifecycle, param} = Build.settle_declaration("recurring", nil)
      assert errors_on(lifecycle, param) == []
    end

    test "the settled pair asks for the instrument that can finish it" do
      {_lifecycle, param} = Build.settle_declaration("recurring", nil)
      assert Build.tbd_target(%{lifecycle_param: param}) == "recurring"
    end

    test "no other shape is converted" do
      # A dated event with no day and a drive with no deadline are both
      # honest, both readable, and both one host tap from complete — and
      # `Reuse.fork` creates the first on purpose. Turning either into `tbd`
      # would tell the desk a group is voting when nobody is.
      assert Build.settle_declaration("dated", nil) == {"dated", nil}
      # Two retired shapes, each passed through unchanged rather than
      # rewritten: `ongoing` (AFTER-PLAN) and `goal` (UX-AUDIT-9). This
      # function's job is "does this become tbd", and the answer for a word it
      # does not know is no — the lifecycle changeset is what refuses them.
      assert Build.settle_declaration("goal", nil) == {"goal", nil}
      assert Build.settle_declaration("ongoing", nil) == {"ongoing", nil}
      assert Build.settle_declaration("tbd", nil) == {"tbd", nil}
      assert Build.settle_declaration("tbd", "recurring") == {"tbd", "recurring"}
      assert Build.settle_declaration("dated", "2026-09-20") == {"dated", "2026-09-20"}
    end
  end

  describe "the shape a gallery clone lands with" do
    test "every routable category maps to a time shape a clone can hold" do
      # The clone door derives the shape from the template's `category` when
      # the envelope declares none, then settles it. A category that mapped to
      # nothing would put the event back where this whole pass found it: no
      # shape, no expectations, and a dock row labelled TODAY.
      for archetype <- Build.valid_archetypes() do
        implied = Archetype.lifecycle(archetype)
        assert is_binary(implied), "#{archetype} implies no time shape"

        {lifecycle, param} = Build.settle_declaration(implied, nil)
        assert lifecycle in Build.valid_lifecycles()
        assert errors_on(lifecycle, param) == [],
               "#{archetype} settles to a pair that will not write"
      end
    end

    test "a series settles to the decision it actually is" do
      assert Build.settle_declaration(Archetype.lifecycle("series"), nil) ==
               {"tbd", "recurring"}
    end

    test "the shapes that need no parameter are untouched by the settle" do
      # `log` → `ongoing` was the other row here until AFTER-PLAN retired both
      # shapes. `decision` is the one left that carries no parameter.
      assert Build.settle_declaration(Archetype.lifecycle("decision"), nil) == {"tbd", nil}
    end
  end

  describe "the param is a closed vocabulary" do
    test "both targets are accepted, and so is none" do
      for p <- ["dated", "recurring", nil], do: assert(errors_on("tbd", p) == [])
    end

    test "a cadence in the tbd slot is refused — the typo this check exists for" do
      # It decides which instrument the page is REQUIRED to carry, so a wrong
      # value quietly asks for the wrong one, or for nothing at all.
      assert :lifecycle_param in errors_on("tbd", "weekly:mon")
    end

    test "the recurring cadence check is unmoved" do
      assert :lifecycle_param in errors_on("recurring", "nonsense")
      assert errors_on("recurring", "weekly:mon") == []
    end

    test "a dated param is still soft, on purpose" do
      assert errors_on("dated", "2026-09-20") == []
    end
  end

  describe "which instrument a decision owes" do
    test "a decision expects both, each under its own condition" do
      assert Archetype.expects("decision") == [
               {"DatePoll", {:when, :tbd_date}},
               {"AvailabilityGrid", {:when, :tbd_slot}},
               {"poll", {:when, :decided_thing}}
             ]
    end

    test "the grid's proposal card exists, so the expectation can actually land" do
      # An expectation with no card is silently unproposable — Shape's own
      # comment says so — which would have made the recurring half of this
      # feature invisible after publish.
      card = Enum.find(CapabilityCards.all(), &(&1.id == "slot_poll"))

      assert card, "the AvailabilityGrid expectation has no card to propose"
      assert card.capability == {:component, "AvailabilityGrid"}
    end
  end

  describe "the lifecycle gate" do
    test "it matches the TUPLE that is actually stashed, not a bare string" do
      # THE REGRESSION. Both writers stash {lifecycle, param}: ai.ex's generate
      # lane after intake, and the evolve lane from the build row. Comparing
      # that to "tbd" is false for every input, so the guarantee never ran.
      src = ai_source()

      refute src =~ ~s|Process.get(:gen_lifecycle) == "tbd"|,
             "the gate is comparing a {lifecycle, param} tuple against a bare string again"

      assert src =~ ~s|{"tbd", param} ->|,
             "the gate no longer matches the stashed tuple shape"
    end

    test "both writers still stash a tuple, which is what makes that match right" do
      src = ai_source()

      assert src =~ "Process.put(:gen_lifecycle, effective_lifecycle)"
      # TIME-SHAPE-PLAN §1: a staged shape rebuild's override comes first, and
      # `lifecycle_override/1` returns the same {lifecycle, param} tuple.
      assert src =~ "Process.put(:gen_lifecycle, lifecycle_override(opts) || stored_lifecycle(build_id))"
      assert src =~ "[l, p] when is_binary(l) and l != \"\" -> {l, p}"
      # …and the note that reads it pattern-matches the same shape (with who
      # picks the day beside it since ROUND-DAY-PLAN, read off the row).
      assert src =~ "defp lifecycle_note({lifecycle, param}, day_by)"
    end
  end
end
