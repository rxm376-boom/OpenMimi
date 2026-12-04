defmodule Autogenesis.PastEventTest do
  @moduledoc """
  ADDING AN EVENT AFTER IT HAPPENED — PAST-PLAN.

  Four things are pinned here, and each of them is a defect that shipped or
  nearly shipped:

    * THE INVARIANT. `retro` can only be true on a dated event whose day has
      passed, enforced in the changeset rather than only at the create door,
      because `set_event_details` is a second way into the same column.

    * A RECORD NEVER COUNTS DOWN. `due_milestones/4` fires on
      `Date.diff == at_days`, so a brunch added the same afternoon would have
      pushed "🎉 X is today" to everybody on it. The negative control below
      produces that exact message off the old milestone set, which is the only
      way to know the guard is the thing preventing it.

    * WHO WAS THERE. Nobody RSVPs to last Saturday, so the guest list is the
      record — and before this the memory of a retro event said "0 people" and
      drew no name chips. A "no" the host recorded still wins, because
      `set_member_rsvp` is the honest tool for "she didn't actually come" and a
      blanket roster read would silently overrule it.

    * ONE READER. The page's own roster block and the memory view must agree
      about one night, so `Rsvps.payload/5` and `Attendance` are asserted
      against each other rather than separately.
  """
  use ExUnit.Case

  alias Autogenesis.{Attendance, Memories, Repo, Rsvps, Sandbox, ShareCopy, Templates}
  alias Autogenesis.Sandbox.Build
  alias Autogenesis.Workers.LifecycleSweeper, as: Sweeper

  @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {}}"

  defp iso(d), do: Date.to_iso8601(d)
  defp today, do: Date.utc_today()

  # MODULE LEVEL, never inside a describe — ExUnit rejects a defp in a
  # describe block, and this trap has cost a run four times in this repo.
  #
  # The email carries os_time PLUS unique_integer, which is the repo's own
  # convention for a DB test: these run the Ecto sandbox in `:auto` mode so
  # their rows OUTLIVE the run, while unique_integer restarts with the VM — an
  # email built from it alone eventually collides with a row an earlier run
  # left behind, and it takes several green runs to surface.
  defp account(prefix) do
    {:ok, user} =
      Autogenesis.Accounts.register_user(%{
        email:
          "#{prefix}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    user
  end

  # `owner_id`, not `user_id`: Ecto's changeset silently DROPS an unknown key,
  # so the wrong one fails at the Postgres null constraint rather than here.
  defp event(owner, opts) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "dinner at ana's",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Dinner at Ana's"
      })

    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Keyword.fetch!(opts, :on))

    # AFTER the lifecycle, exactly as apply_creation_declarations does it: the
    # changeset judges `retro` against the day the lifecycle just wrote.
    if Keyword.get(opts, :retro, false) do
      {:ok, _} = Sandbox.set_event_details(build.id, %{"retro" => true})
    end

    Sandbox.get_build!(build.id)
  end

  # ══ THE INVARIANT ════════════════════════════════════════════════════════

  describe "a record can only be a record of something that happened" do
    test "the day it happened, today included" do
      assert Build.day_has_passed?(%{lifecycle: "dated", lifecycle_param: "2020-01-01"})
      assert Build.day_has_passed?(%{lifecycle: "dated", lifecycle_param: iso(today())})
      # A brunch added the same afternoon really did happen.
      refute Build.day_has_passed?(%{
               lifecycle: "dated",
               lifecycle_param: iso(Date.add(today(), 1))
             })
    end

    test "only a dated event has a day to have passed" do
      refute Build.day_has_passed?(%{lifecycle: "recurring", lifecycle_param: "weekly:thu"})
      refute Build.day_has_passed?(%{lifecycle: "tbd", lifecycle_param: "dated"})
      refute Build.day_has_passed?(%{lifecycle: "ongoing", lifecycle_param: nil})
      # An incoherent claim is refused rather than guessed at.
      refute Build.day_has_passed?(%{lifecycle: "dated", lifecycle_param: "soon"})
      refute Build.day_has_passed?(%{lifecycle: "dated", lifecycle_param: nil})
      refute Build.day_has_passed?(%{})
    end

    test "the changeset refuses retro on an event that has not happened" do
      forthcoming = %Build{lifecycle: "dated", lifecycle_param: iso(Date.add(today(), 3))}
      cs = Build.details_changeset(forthcoming, %{"retro" => true})

      refute cs.valid?
      # The error we MEAN, not merely "it failed" — this changeset has a dozen
      # other ways to be invalid.
      assert {"can only be set on a dated event whose day has passed", _} = cs.errors[:retro]
    end

    test "...and accepts it on one that has" do
      happened = %Build{lifecycle: "dated", lifecycle_param: "2026-09-05"}
      assert Build.details_changeset(happened, %{"retro" => true}).valid?
    end

    test "turning it OFF is never refused" do
      # The guard is on the claim, not on the column: a host correcting a
      # mistake must not be trapped by the rule that let them make it.
      forthcoming = %Build{lifecycle: "dated", lifecycle_param: iso(Date.add(today(), 3))}
      assert Build.details_changeset(forthcoming, %{"retro" => false}).valid?
    end
  end

  # ══ A RECORD NEVER COUNTS DOWN ═══════════════════════════════════════════

  describe "the arc a record gets" do
    test "the wrap and nothing else" do
      keys =
        %{retro: true, lifecycle: "dated", lifecycle_param: "2026-09-01"}
        |> Sweeper.milestones_for()
        |> Enum.map(fn {k, _, _} -> k end)

      assert keys == ["wrap"]
    end

    test "an ordinary dated event keeps the whole arc" do
      keys =
        %{lifecycle: "dated"} |> Sweeper.milestones_for() |> Enum.map(fn {k, _, _} -> k end)

      assert keys == ["d7", "d1", "d0", "wrap"]
    end

    test "a brunch added the same afternoon pushes nothing today" do
      # The anchor is the day the RECORD was opened, so on day zero the wrap
      # (at -1) is not due.
      record = %{retro: true, lifecycle: "dated", lifecycle_param: iso(today())}

      assert Sweeper.due_milestones(
               today(),
               today(),
               MapSet.new(),
               Sweeper.milestones_for(record)
             ) == []
    end

    test "NEGATIVE CONTROL: without the retro clause it would have announced it" do
      # The same day, the same event, the milestone set a dated event gets.
      # This is the message the guard exists to prevent, produced on demand.
      [{stamped, msg_fn}] =
        Sweeper.due_milestones(
          today(),
          today(),
          MapSet.new(),
          Sweeper.milestones_for(%{lifecycle: "dated"})
        )

      assert String.starts_with?(stamped, "d0:")
      assert msg_fn.("Brunch") == "🎉 Brunch is today"
    end

    test "the wrap fires the day after the record was opened, however late it was added" do
      # An event added ten days after the fact: the old anchor (its own day)
      # put every milestone in the past, so it got no photo ask at all.
      opened = today()

      assert [{stamped, msg_fn}] =
               Sweeper.due_milestones(
                 opened,
                 Date.add(opened, 1),
                 MapSet.new(),
                 Sweeper.milestones_for(%{retro: true, lifecycle: "dated"})
               )

      assert stamped == "wrap:#{iso(opened)}"
      assert msg_fn.("Dinner at Ana's") == "That's a wrap on Dinner at Ana's"
    end

    test "and never twice" do
      opened = today()

      assert Sweeper.due_milestones(
               opened,
               Date.add(opened, 1),
               MapSet.new(["wrap:#{iso(opened)}"]),
               Sweeper.milestones_for(%{retro: true, lifecycle: "dated"})
             ) == []
    end
  end

  # ══ THE RECORD EXEMPLAR ══════════════════════════════════════════════════

  describe "the record exemplar" do
    test "the slug the server clones resolves to a real template" do
      # The client never spells this slug; it asks for a past event. This is
      # the guard that fires if the file is renamed or removed.
      assert %{} = Templates.record_template()
      assert Templates.record_template()["slug"] == Templates.record_slug()
    end

    test "it is never a generation exemplar" do
      # Routing it would mean intake classifying a request as something that
      # already happened — the lane PAST-PLAN §1 leaves closed.
      refute Templates.record_slug() in Templates.routable_slugs()
    end

    test "and never a gallery card" do
      # A template earns a card only as an OCCASION, and a record is not an
      # occasion anybody picks off a shelf.
      slugs = Enum.map(Templates.list_summaries(), & &1["slug"])
      refute Templates.record_slug() in slugs
    end

    test "it declares no memories pointer, so the platform drop is the one home" do
      # A declared pointer is the OPT-OUT from the platform's leave-behind
      # (FACTS-HANDOFF §1). If this exemplar declared one, every retro event
      # would have two homes and lose the drop's approval gate and presign.
      assert is_nil(Memories.spec(Templates.record_template()["ast"]))
    end

    test "its occasion shape is one the platform asks for photographs on" do
      # `Archetype.afterwards/1` is what offers the drop and what keys both
      # photo asks. A record whose shape said :none would have nowhere to put
      # the photographs it exists to collect.
      archetype = Templates.record_template()["category"]
      assert archetype in Build.valid_archetypes()
      assert Autogenesis.Archetype.afterwards(archetype) == :photos
    end
  end

  # ══ THE COPY ═════════════════════════════════════════════════════════════

  describe "a record's link is not an invitation" do
    test "it neither invites nor asks for an RSVP" do
      build = %Build{
        title: "Dinner at Ana's",
        lifecycle: "dated",
        lifecycle_param: "2026-09-05",
        retro: true,
        archetype: "gathering",
        photo_drop: true
      }

      text = ShareCopy.invite_text(build, "Mimi", nil)

      refute text =~ "invited"
      refute text =~ "RSVP"
      assert text =~ "Dinner at Ana's"
      # There is somewhere to put them, so it asks for them.
      assert text =~ "photos"
    end

    test "and does not promise a photo box the event has not got" do
      # Same rule the two photo nudges follow: ask only where there is
      # somewhere to put it. A decision reached this through its SHAPE until
      # AFTER-PLAN §4 gave every shape a drop; the host's switch reaches it now.
      build = %Build{
        title: "The AGM",
        lifecycle: "dated",
        lifecycle_param: "2026-09-05",
        retro: true,
        archetype: "decision",
        photo_drop: false
      }

      text = ShareCopy.invite_text(build, nil, nil)

      refute text =~ "photos"
      assert text =~ "look back"
    end

    test "and asks a files-shaped occasion for what it actually left" do
      # "Tap in for the photos" promises a decision the one thing it is least
      # likely to have.
      build = %Build{
        title: "The AGM",
        lifecycle: "dated",
        lifecycle_param: "2026-09-05",
        retro: true,
        archetype: "decision",
        photo_drop: true
      }

      text = ShareCopy.invite_text(build, nil, nil)

      assert text =~ "look back"
      assert text =~ "files"
      refute text =~ "tap in for the photos"
    end

    test "an ordinary event's invitation is untouched" do
      build = %Build{
        title: "Game Night",
        lifecycle: "dated",
        lifecycle_param: "2026-12-05",
        retro: false
      }

      assert ShareCopy.invite_text(build, nil, nil) =~ "You're invited to Game Night"
    end
  end

  # ══ WHO WAS THERE (against the database) ═════════════════════════════════

  describe "the guest list is the record" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
      :ok
    end

    test "everybody invited to a record was there, with nobody having answered" do
      owner = account("owner")
      guest = account("guest")
      build = event(owner, on: "2026-09-05", retro: true)
      Sandbox.add_member(build, guest.id, "invite")

      assert build.retro == true
      # Not one rsvp row exists, which is the whole point.
      assert Rsvps.counts(build.id).going == 0

      assert Attendance.count(build, Rsvps.counts(build.id)) == 2
      assert length(Attendance.names(build)) == 2
    end

    test "a no the host recorded still wins" do
      owner = account("owner")
      absent = account("absent")
      build = event(owner, on: "2026-09-05", retro: true)
      Sandbox.add_member(build, absent.id, "invite")
      {:ok, _} = Rsvps.set(build.id, Integer.to_string(absent.id), %{"status" => "no"})

      keys = Attendance.keys(build)

      refute Integer.to_string(absent.id) in keys
      assert Integer.to_string(owner.id) in keys
      assert Attendance.count(build, Rsvps.counts(build.id)) == 1
    end

    test "an ordinary past event still reads its RSVPs" do
      owner = account("owner")
      came = account("came")
      never = account("never")
      build = event(owner, on: "2026-09-05", retro: false)
      Sandbox.add_member(build, came.id, "invite")
      Sandbox.add_member(build, never.id, "invite")
      {:ok, _} = Rsvps.set(build.id, Integer.to_string(came.id), %{"status" => "going"})

      keys = Attendance.keys(build)

      assert keys == [Integer.to_string(came.id)]
      # ...and NOT the roster: the person who never answered is not a person
      # who came, on an event that really did take RSVPs.
      refute Integer.to_string(never.id) in keys
    end

    test "the page's roster and the memory view agree about one night" do
      # THE DRIFT PAIR. `Rsvps.payload/5` is what the Rsvp component draws and
      # `Attendance` is what the memory view draws; computed apart they could
      # disagree, and a payload that listed six names under "0 going" was the
      # first version of this.
      owner = account("owner")
      guest = account("guest")
      build = event(owner, on: "2026-09-05", retro: true)
      Sandbox.add_member(build, guest.id, "invite")

      members =
        Enum.map([owner, guest], fn u ->
          %{"user_id" => to_string(u.id), "signature_name" => "Someone"}
        end)

      payload = Rsvps.payload(build, members, to_string(owner.id))

      assert length(payload["going"]) == Attendance.count(build, Rsvps.counts(build.id))
      assert payload["counts"]["going"] == length(payload["going"])
      assert payload["counts"]["headcount"] == length(payload["going"])
      # Nobody is outstanding on a record — everyone answered by being there.
      assert payload["not_responded"] == []
      assert payload["counts"]["not_responded"] == 0
    end
  end
end
