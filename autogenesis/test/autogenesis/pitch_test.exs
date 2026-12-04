defmodule Autogenesis.PitchTest do
  @moduledoc """
  FACTS-HANDOFF §2 — THE EVENT'S ONE LINE.

  26 templates seeded a `pitch` and nothing outside the page ever read it, so
  the invite and the chat preview described the event worse than the event's
  own page did. Pure: the resolution is a function of an AST, the validator
  takes a tree, and `ShareCopy` is pure over a build map — the only impure
  half is `Pitch.of/1` reading the store, which is `Memories.cover/1`'s
  arrangement exactly and is covered where the build fixtures are.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Pitch, PitchValidator, ShareCopy}

  @source_dir Path.expand("../../priv/templates", __DIR__)
  @today ~D[2026-09-02]
  @line "Back room, our music, and a cake far too big for the number of us."

  defp docs_on_disk do
    @source_dir
    |> File.ls!()
    |> Enum.filter(&String.ends_with?(&1, ".json"))
    |> Enum.map(fn name ->
      {Path.rootname(name), @source_dir |> Path.join(name) |> Autogenesis.SourceText.read!() |> Jason.decode!()}
    end)
  end

  describe "which key holds the line" do
    test "undeclared reads the corpus's own name, and only when it is a usable string" do
      # THE DEFAULT IS THE WHOLE REASON THIS NEEDS NO CORPUS SWEEP: all 26
      # pages that seed one already call it `pitch`, the same way memories'
      # `media` defaults to the `image_url` every photo surface already used.
      assert Pitch.key_for(%{"state" => %{"pitch" => "One line."}}) == "pitch"

      # A page that seeds the name as something that is not a sentence is not
      # making this claim, and is left alone rather than read wrongly.
      assert Pitch.key_for(%{"state" => %{"pitch" => 12}}) == nil
      assert Pitch.key_for(%{"state" => %{"pitch" => "  "}}) == nil
      assert Pitch.key_for(%{"state" => %{"other" => "One line."}}) == nil
      assert Pitch.key_for(%{}) == nil
      assert Pitch.key_for(nil) == nil
    end

    test "a declaration names a different key, and tolerates the $state. spelling" do
      ast = %{"pitch" => "tagline", "state" => %{"tagline" => "Walk-ins welcome."}}
      assert Pitch.key_for(ast) == "tagline"

      assert Pitch.key_for(%{"pitch" => "$state.tagline", "state" => %{}}) == "tagline"
      assert Pitch.key_for(%{"pitch" => "  tagline  ", "state" => %{}}) == "tagline"
    end

    test "a declaration WINS over a seeded pitch, because it is the page speaking" do
      ast = %{"pitch" => "tagline", "state" => %{"pitch" => "no", "tagline" => "yes"}}
      assert Pitch.key_for(ast) == "tagline"
    end

    test "an EMPTY declaration means no, and a MALFORMED one means nothing at all" do
      # The two are different and the difference is deliberate. Naming an empty
      # key is a page saying "not this one", and quietly reading `pitch`
      # instead would be the platform overruling it.
      assert Pitch.key_for(%{"pitch" => "", "state" => %{"pitch" => "One line."}}) == nil

      # A NON-STRING declaration is not a statement, it is a mistake — so the
      # reader falls through to the default rather than punishing the page for
      # it. The validator refuses that tree at build time, so this leniency is
      # only ever reached by something already rejected; the reader is
      # deliberately the more forgiving of the two.
      assert Pitch.key_for(%{"pitch" => 7, "state" => %{"pitch" => "One line."}}) == "pitch"
    end
  end

  describe "what makes a stored value usable off the page" do
    test "flattened to one line, because the EditInline that writes it is multiline" do
      # A newline inside an OG description breaks the preview outright.
      assert Pitch.clean("Two broths,\n  one night only.") == "Two broths, one night only."
      assert Pitch.clean("  padded  ") == "padded"
    end

    test "a paragraph is REFUSED rather than truncated" do
      # Refusing costs nothing here: the caller falls back to the platform's
      # own sentence and the page keeps rendering the text either way. Cutting
      # somebody's writing off mid-word in a link preview is the worse answer.
      long = String.duplicate("a", Pitch.max_length() + 1)
      assert Pitch.clean(long) == nil
      assert Pitch.clean(String.duplicate("a", Pitch.max_length())) != nil
    end

    test "nothing is nothing" do
      assert Pitch.clean("") == nil
      assert Pitch.clean("   ") == nil
      assert Pitch.clean(nil) == nil
      assert Pitch.clean(42) == nil
    end
  end

  describe "the validator" do
    test "a page that declares nothing is not this validator's business" do
      assert PitchValidator.validate(%{}) == :ok
      assert PitchValidator.validate(%{"state" => %{"pitch" => "One line."}}) == :ok
      assert PitchValidator.validate(nil) == :ok
    end

    test "a good declaration passes" do
      assert PitchValidator.validate(%{
               "pitch" => "tagline",
               "state" => %{"tagline" => "Walk-ins welcome, bookings loved."}
             }) == :ok
    end

    test "it catches the silent one: a key that is not seeded" do
      {:error, [msg]} = PitchValidator.validate(%{"pitch" => "tagline", "state" => %{}})
      assert msg =~ "not a seeded state key"
      # The message has to say where the damage shows up, because it does not
      # show up on the page the author is looking at.
      assert msg =~ "invite"
    end

    test "and the rest of the grammar" do
      assert {:error, [m1]} = PitchValidator.validate(%{"pitch" => "", "state" => %{}})
      assert m1 =~ "empty string"

      assert {:error, [m2]} =
               PitchValidator.validate(%{"pitch" => "$state.a.b", "state" => %{}})

      assert m2 =~ "not a key"

      assert {:error, [m3]} =
               PitchValidator.validate(%{"pitch" => "n", "state" => %{"n" => 3}})

      assert m3 =~ "one line is a string"

      assert {:error, [m4]} = PitchValidator.validate(%{"pitch" => %{"source" => "x"}})
      assert m4 =~ "bare name"

      assert {:error, [m5]} =
               PitchValidator.validate(%{
                 "pitch" => "p",
                 "state" => %{"p" => String.duplicate("a", Pitch.max_length() + 1)}
               })

      assert m5 =~ "over-long"
    end
  end

  describe "what travels" do
    test "a contentless lead is REPLACED by the host's line" do
      # "An event on Mimi" is the platform admitting it knows nothing, and the
      # host's own sentence beats it outright.
      build = %{lifecycle: "ongoing"}

      assert ShareCopy.description(build, nil, @today) =~ "A live event on Mimi"

      got = ShareCopy.description(build, nil, @today, pitch: @line)
      assert got =~ @line
      refute got =~ "A live event on Mimi"
    end

    test "a lead that says something KEEPS ITS PLACE, and the line follows it" do
      # A chat client truncates from the right, and the date is what a preview
      # is read for — so the fact goes first and the character second.
      build = %{lifecycle: "dated", lifecycle_param: "2026-09-05"}
      got = ShareCopy.description(build, nil, @today, pitch: @line)

      assert got =~ "Sat, Sep 5"
      assert got =~ @line

      assert :binary.match(got, "Sat, Sep 5") < :binary.match(got, @line),
             "the date must come before the pitch"
    end

    test "the invite OPENS with it, and reads as one piece" do
      build = %{lifecycle: "dated", lifecycle_param: "2026-09-05", title: "Book club"}

      assert ShareCopy.invite_text(build, "Sam", nil, @line) ==
               @line <>
                 " You're invited to Book club, Sat, Sep 5. " <>
                 "Tap in to RSVP and see the plan. – Sam"
    end

    test "a line with no full stop gets one, so it cannot run into the invite" do
      build = %{lifecycle: "ongoing", title: "Book club"}
      got = ShareCopy.invite_text(build, nil, nil, "Walk-ins welcome")
      assert got =~ "Walk-ins welcome. Come join Book club"
    end

    test "NO PITCH IS EXACTLY AS IT WAS — both readers, all five shapes" do
      # The whole corpus is 58 pages without one, so the no-pitch path is the
      # common path and must not have moved a character.
      for lc <- ~w(dated recurring goal tbd ongoing) do
        build = %{lifecycle: lc, lifecycle_param: "2026-09-05", title: "Book club"}

        assert ShareCopy.description(build, "12 going", @today, pitch: nil) ==
                 ShareCopy.description(build, "12 going", @today)

        assert ShareCopy.invite_text(build, "Sam", "12 going", nil) ==
                 ShareCopy.invite_text(build, "Sam", "12 going")
      end
    end

    test "an unusable pitch is dropped at the reader, not passed through" do
      build = %{lifecycle: "ongoing", title: "Book club"}
      long = String.duplicate("a", Pitch.max_length() + 1)

      assert ShareCopy.invite_text(build, nil, nil, long) ==
               ShareCopy.invite_text(build, nil, nil)

      assert ShareCopy.description(build, nil, @today, pitch: "   ") ==
               ShareCopy.description(build, nil, @today)
    end
  end

  describe "the corpus" do
    test "every page that seeds a line is readable, declared or not" do
      rows =
        for {slug, doc} <- docs_on_disk(),
            is_map(doc["ast"]),
            key = Pitch.key_for(doc["ast"]),
            do: {slug, key, get_in(doc, ["ast", "state", key])}

      # 26 undeclared `pitch` + the three that call it `tagline`.
      assert length(rows) >= 29

      for {slug, _key, value} <- rows do
        assert Pitch.clean(value) != nil,
               "#{slug}: declares a line the platform cannot use"
      end
    end

    test "every declaration in the corpus passes its own validator" do
      for {slug, doc} <- docs_on_disk(), is_map(doc["ast"]), doc["ast"]["pitch"] != nil do
        assert PitchValidator.validate(doc["ast"]) == :ok, "#{slug} fails PitchValidator"
      end
    end

    test "the declared ones are the pages that call the key something else" do
      declared =
        for {slug, doc} <- docs_on_disk(), is_map(doc["ast"]), doc["ast"]["pitch"] != nil, do: slug

      assert Enum.sort(declared) == ~w(food-truck)
    end
  end
end
