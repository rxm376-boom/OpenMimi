defmodule Autogenesis.LeaveBehindTest do
  @moduledoc """
  FACTS-HANDOFF §1 — the platform provides a home for what the event leaves
  behind, and §1.5 — one reader of "does this event have photos".

  THE DEFECT: `memories` was a DECLARATION and nothing guaranteed one. 4 of 84
  exemplars declared it and 48 of the 52 gathering/trip/day_of/series templates
  had nowhere for a photograph to land — while the platform ASKED for them
  anyway, in the wrap line the day after and the archive nudge a week later.
  Every read surface was built and the write was left to whatever the model
  happened to draw.

  What is pinned here: who is offered a home (the archetype's own table, not a
  new list), that a page's own gallery always wins, that the host's switch
  takes the drop away without taking the switch away with it, that the rows
  really land in the reserved collection and come back out, that they never
  become page state, and that the brief and the archive now count the same
  photographs.
  """
  use ExUnit.Case

  alias Autogenesis.{Collections, Memories, MemoriesValidator, Sandbox}

  @no_pointer ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})
  # A page that built its own gallery and said so.
  @declared ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{"photos":[]},"schemas":{"photos":{"fields":{"image_url":"text"}}},"memories":{"source":"photos","media":"image_url"}})
  # A page with a photo COMPONENT and no declaration — the shape §1.5 is about.
  @component_only ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[{"type":"PhotoGallery","data_source":"$state.snaps"}]}},"state":{"snaps":[]}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)
    :ok
  end

  # Unique across RUNS, not just within one — these rows outlive the run in
  # :auto mode and `unique_integer` restarts with the VM.
  defp account do
    {:ok, user} =
      Autogenesis.Accounts.register_user(%{
        email: "leave-behind-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    user
  end

  defp event(owner, ast, details \\ %{"archetype" => "gathering"}) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "A housewarming",
        raw_code: ast,
        owner_id: owner.id,
        title: "Housewarming"
      })

    if details != %{}, do: {:ok, _} = Sandbox.set_event_details(build.id, details)
    Sandbox.get_build!(build.id)
  end

  defp drop(build, id, extra \\ %{}) do
    :ok =
      Collections.insert(
        build.id,
        Memories.platform_source(),
        Map.merge(%{"id" => id, "image_url" => "https://x/#{id}.jpg"}, extra)
      )

    build
  end

  describe "who is offered one" do
    test "the archetype's own table decides, and it is not a second list" do
      # `Archetype.afterwards/1` already answered "what is this occasion asked
      # for afterwards" for the two nudges. The home is offered to exactly the
      # shapes that are asked.
      for a <- ~w(gathering trip day_of) do
        assert Memories.offers_home?(%{archetype: a}), "#{a} leaves something behind"
        refute Memories.takes_files?(%{archetype: a}), "#{a}'s drop is photos and videos"
      end

      # AFTER-PLAN §4: these used to be offered nothing at all. They leave
      # notes and write-ups, so they get the drop AND it takes documents.
      # (`drive` was the third and went with its shape — UX-AUDIT-9.)
      for a <- ~w(series decision) do
        assert Memories.offers_home?(%{archetype: a}), "#{a} leaves something behind"
        assert Memories.takes_files?(%{archetype: a}), "#{a}'s drop should take files"
      end
    end

    test "the host's switch takes the DROP away and leaves the SWITCH there" do
      off = %{archetype: "gathering", photo_drop: false}
      refute Memories.platform_home?(off)
      # If the control were drawn on platform_home?/1 it would vanish the
      # moment it was used, and there would be no way back.
      assert Memories.offers_home?(off)
    end

    test "and an unset column reads as on, so no existing event loses anything" do
      assert Memories.platform_home?(%{archetype: "gathering"})
      assert Memories.platform_home?(%{archetype: "gathering", photo_drop: true})
    end
  end

  describe "a page's own gallery always wins" do
    test "the declared pointer is what spec_for hands back" do
      ast = Jason.decode!(@declared)
      assert %{source: "photos"} = Memories.spec_for(ast, %{archetype: "gathering"})
    end

    test "and without one, the platform's reserved home" do
      ast = Jason.decode!(@no_pointer)
      spec = Memories.spec_for(ast, %{archetype: "gathering"})
      assert spec.source == Memories.platform_source()
      assert spec.media == "image_url"
      assert spec.kind == "kind"
    end

    test "a photo COMPONENT is not a declaration — that is the whole point of the pointer" do
      ast = Jason.decode!(@component_only)
      assert Memories.spec_for(ast, %{archetype: "gathering"}).source == Memories.platform_source()
    end

    # Until AFTER-PLAN §4 a series reached this through its SHAPE (it answered
    # `:none`). No shape does now, so the host's switch is the one way a page
    # with no gallery of its own ends up with no home at all.
    test "nothing at all when there is no gallery and the host turned the drop off" do
      assert Memories.spec_for(Jason.decode!(@no_pointer), %{archetype: "series", photo_drop: false}) == nil
    end
  end

  describe "the rows really land there" do
    test "a page with no gallery reads the platform's collection" do
      owner = account()
      build = owner |> event(@no_pointer) |> drop("p1") |> drop("p2")

      assert Memories.count(build) == 2
      assert Enum.map(Memories.items(build), & &1["url"]) == ["https://x/p1.jpg", "https://x/p2.jpg"]
      assert Memories.home?(build)
    end

    test "a page that declared its own home does NOT read the reserved one" do
      # Two homes on one event is the thing this must never become.
      owner = account()
      build = owner |> event(@declared) |> drop("p1")

      assert Memories.count(build) == 0
    end

    # These two used a decision to mean "a shape the platform offers nothing
    # to". AFTER-PLAN §4 gave every shape a drop, so the host's switch is what
    # reaches the same path now — on a decision, whose drop takes files, so the
    # third afterwards value is covered by the same promise.
    test "a drop the host turned off neither asks nor takes" do
      owner = account()
      build = event(owner, @no_pointer, %{"archetype" => "decision", "photo_drop" => false})

      assert Memories.count(build) == 0
      refute Memories.home?(build)
    end

    test "what came in before the drop was turned off is still shown" do
      # The platform stops asking for more; what people added is not taken
      # away.
      owner = account()
      build = owner |> event(@no_pointer, %{"archetype" => "decision"}) |> drop("p1")
      {:ok, _} = Sandbox.set_event_details(build.id, %{"photo_drop" => false})
      off = Sandbox.get_build!(build.id)

      assert Memories.count(off) == 1
      refute Memories.home?(off)
    end

    test "the host's switch stops ADDING and never hides what is already there" do
      owner = account()
      build = owner |> event(@no_pointer) |> drop("p1")
      assert Memories.count(build) == 1

      {:ok, _} = Sandbox.set_event_details(build.id, %{"photo_drop" => false})
      off = Sandbox.get_build!(build.id)

      # Nothing asks for more, and nothing more is taken...
      refute Memories.home?(off)
      refute Memories.accepts?(Jason.decode!(off.raw_code), off)
      # ...but the album, the wall, the export and account deletion still find
      # the photograph that came in (PRODUCT-FLOW "Switches that do more than
      # they say").
      assert Memories.count(off) == 1

      {:ok, _} = Sandbox.set_event_details(build.id, %{"photo_drop" => true})
      assert Memories.count(Sandbox.get_build!(build.id)) == 1
    end

    test "an event with the switch off and nothing in it has no home at all" do
      owner = account()
      off = event(owner, @no_pointer, %{"archetype" => "gathering", "photo_drop" => false})

      assert Memories.spec_for(Jason.decode!(off.raw_code), off) == nil
      assert Memories.count(off) == 0
    end

    test "a kind it does not recognise is read off the file, not assumed" do
      owner = account()

      build =
        owner
        |> event(@no_pointer)
        |> drop("clip", %{"image_url" => "https://x/clip.mp4", "kind" => "movie"})

      assert [%{"kind" => "video"}] = Memories.items(build)
    end
  end

  describe "one reader of \"does this event have photos\" (§1.5)" do
    test "both desk numbers come from ONE read of the same rows" do
      # Counted apart they could disagree about one album — the exact failure
      # this item is about, one layer down.
      owner = account()
      build = owner |> event(@no_pointer) |> drop("p1") |> drop("p2")

      assert Memories.counts(build) == %{count: 2, pending: 0}
      assert Memories.counts(%{}) == %{count: 0, pending: 0}
    end

    test "a PhotoGallery with rows and no declaration is not the same thing as a home" do
      # It used to be counted as photos, and `Archive` never agreed: the tile
      # read the pointer. A page that counted here and had no archive tile was
      # the disagreement in one direction; a pointer over a List-drawn
      # collection was the other.
      owner = account()
      build = event(owner, @component_only)
      Sandbox.Store.put_quiet(build.id, "app_state", %{"snaps" => [%{"id" => "a", "image_url" => "https://x/a.jpg"}]})

      assert Memories.counts(Sandbox.get_build!(build.id)).count == 0
    end

    test "and the brief reads the pointer rather than a list of component names" do
      src = Path.expand("../../lib/autogenesis/event_brief.ex", __DIR__) |> Autogenesis.SourceText.read!()

      assert src =~ "Autogenesis.Memories.count_from(ast, state)"
      assert src =~ "media = Autogenesis.Memories.counts(build)"

      refute src =~ ~s|photos: count_component_rows(|,
             "the brief is counting photos by component type again"

      # `messages` still does, and correctly — there is no messages pointer.
      assert src =~ ~s|messages: count_component_rows(|
    end

    test "the pure half reads the declaration and says nothing it cannot see" do
      ast = Jason.decode!(@declared)
      state = %{"photos" => [%{"id" => "a", "image_url" => "https://x/a.jpg"}]}

      assert Memories.count_from(ast, state) == 1
      assert Memories.count_from(Jason.decode!(@no_pointer), state) == 0
      assert Memories.count_from(nil, nil) == 0
    end
  end

  describe "the reserved names" do
    test "a page may not declare either of them" do
      for name <- [Memories.platform_source(), Autogenesis.Rsvps.platform_waitlist()] do
        assert {:error, [msg]} = MemoriesValidator.validate(%{"state" => %{name => []}})
        assert msg =~ "reserved platform collection"

        assert {:error, [_]} = MemoriesValidator.validate(%{"schemas" => %{name => %{"fields" => %{}}}})
        assert {:error, [_]} = MemoriesValidator.validate(%{"collections" => %{name => %{}}})
      end
    end

    test "and an ordinary page is untouched" do
      assert MemoriesValidator.validate(Jason.decode!(@declared)) == :ok
      assert MemoriesValidator.validate(Jason.decode!(@no_pointer)) == :ok
    end

    test "the platform's rows never become page state" do
      # A collection write mirrors its rows into state[<name>] for the UI to
      # rebind. These are read per viewer and through the approval gate, so
      # mirroring them would hand every socket the ungated list.
      channel =
        Path.expand("../../lib/autogenesis_web/channels/build_channel.ex", __DIR__) |> Autogenesis.SourceText.read!()

      assert channel =~ "Map.delete(ns, Autogenesis.Memories.platform_source())"
      assert channel =~ "Map.delete(ns, Autogenesis.Rsvps.platform_waitlist())"
    end
  end

  describe "the nudges stop asking for what there is nowhere to put" do
    test "the wrap's photo ask checks home?/1 first" do
      src = Path.expand("../../lib/autogenesis/workers/lifecycle_sweeper.ex", __DIR__) |> Autogenesis.SourceText.read!()

      # The wrap line (the day after). The week-later archive nudge that also
      # checked it was removed Sep 16 2026 – nothing scheduled goes out later
      # than the day after.
      refute src =~ "maybe_archive_nudge"
      assert src =~ "if Autogenesis.Memories.home?(build), do: \" – add the photos you took while they're fresh\""
    end

    test "an event with a home is asked; one without is not" do
      owner = account()
      assert Memories.home?(event(owner, @no_pointer))
      assert Memories.home?(event(owner, @declared))
      # A series had no home until AFTER-PLAN §4 gave its shape the drop; the
      # host's own switch is now the one way a page with no gallery has none.
      assert Memories.home?(event(owner, @no_pointer, %{"archetype" => "series"}))
      refute Memories.home?(event(owner, @no_pointer, %{"archetype" => "series", "photo_drop" => false}))
      refute Memories.home?(event(owner, @no_pointer, %{"archetype" => "gathering", "photo_drop" => false}))
    end
  end
end
