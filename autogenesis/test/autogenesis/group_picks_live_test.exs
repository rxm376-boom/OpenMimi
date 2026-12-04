defmodule Autogenesis.GroupPicksLiveTest do
  @moduledoc """
  GROUP-PICKS on a LIVE event — through the real store, the real lifecycle
  writer and the real quick-publish ship, because every door that says "the
  group picks" after generation arrives here and the pure tests cannot see a
  version row, a store record or a vote count.
  """
  use ExUnit.Case

  alias Autogenesis.{Collections, GroupPicks, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)
    :ok
  end

  @ast Jason.encode!(%{
         "initial_screen" => "home",
         "state" => %{},
         "screens" => %{
           "home" => %{
             "type" => "Page",
             "children" => [
               %{"type" => "Band", "background" => "accent", "children" => []},
               %{"type" => "Section", "title" => "Who's in", "children" => [%{"type" => "Rsvp"}]}
             ]
           }
         }
       })

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp event do
    {:ok, user} = Autogenesis.Accounts.register_user(%{email: "picks-#{unique()}@example.com"})
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: @ast, owner_id: user.id, title: "Picnic"})
    {user, build}
  end

  defp page(build_id), do: Jason.decode!(Sandbox.get_build!(build_id).raw_code)
  defp titles(ast), do: Enum.map(ast["screens"]["home"]["children"], & &1["title"])

  test "saying the group picks the day puts the vote under the opening, and a set day takes it back" do
    {user, build} = event()

    Sandbox.set_lifecycle(build.id, "tbd", nil)
    assert :ok = GroupPicks.sync(build.id, user.id)
    assert titles(page(build.id)) == [nil, "When are we doing this?", "Who's in"]

    # Idempotent: a second save with nothing changed ships nothing.
    versions = Sandbox.count_app_versions_for_build(build.id)
    assert :ok = GroupPicks.sync(build.id, user.id)
    assert Sandbox.count_app_versions_for_build(build.id) == versions

    Sandbox.set_lifecycle(build.id, "dated", "2031-06-01")
    assert :ok = GroupPicks.sync(build.id, user.id)
    assert titles(page(build.id)) == [nil, "Who's in"]
  end

  test "a vote people have answered is never taken away without the host saying so" do
    {user, build} = event()

    Sandbox.set_lifecycle(build.id, "tbd", nil)
    :ok = GroupPicks.sync(build.id, user.id)

    poll =
      page(build.id)["screens"]["home"]["children"]
      |> Enum.at(1)
      |> Map.fetch!("children")
      |> hd()

    :ok = Collections.insert(build.id, poll["collection"], %{"id" => "v1", "date" => "2031-06-01", "user_id" => "#{user.id}"})

    fresh = Sandbox.get_build!(build.id)
    assert {"day", 1} = GroupPicks.votes_at_stake(fresh, %{lifecycle: "dated", lifecycle_param: "2031-06-01"})

    Sandbox.set_lifecycle(build.id, "dated", "2031-06-01")
    assert {:votes, "day", 1} = GroupPicks.sync(build.id, user.id)
    assert "When are we doing this?" in titles(page(build.id))

    assert :ok = GroupPicks.sync(build.id, user.id, confirm_retract: true)
    refute "When are we doing this?" in titles(page(build.id))
  end

  test "the place vote is declared once and settled by a place with a name" do
    {user, build} = event()

    GroupPicks.declare_place_vote(build.id, true)
    :ok = GroupPicks.sync(build.id, user.id)
    assert "Where should we go?" in titles(page(build.id))
    assert GroupPicks.place_vote?(Sandbox.get_build!(build.id))

    Sandbox.set_event_details(build.id, %{"location" => %{"name" => "The park"}})
    refute GroupPicks.place_vote?(Sandbox.get_build!(build.id))
    :ok = GroupPicks.sync(build.id, user.id)
    refute "Where should we go?" in titles(page(build.id))
  end

  test "a vote the host deleted in edit mode is not put back by an unrelated save" do
    {user, build} = event()

    Sandbox.set_lifecycle(build.id, "tbd", nil)
    :ok = GroupPicks.sync(build.id, user.id)

    without =
      page(build.id)
      |> update_in(["screens", "home", "children"], &List.delete_at(&1, 1))

    {:ok, _} = Sandbox.update_build(Sandbox.get_build!(build.id), %{raw_code: Jason.encode!(without)})

    assert :ok = GroupPicks.sync(build.id, user.id)
    assert titles(page(build.id)) == [nil, "Who's in"]
  end

  describe "the wait screen's door (set_build_facts, through a real UserChannel)" do
    import Phoenix.ChannelTest
    @endpoint AutogenesisWeb.Endpoint

    defp join(user) do
      {:ok, _, socket} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{user.id}", %{user_id: user.id})
        |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{user.id}", %{})

      socket
    end

    test "a place vote is set, answered in the form, and settled by naming a place" do
      {user, build} = event()
      s = join(user)

      ref = push(s, "set_build_facts", %{"build_id" => build.id, "place_vote" => true})
      assert_reply ref, :ok, %{facts: %{"form" => form}}, 2000
      assert Enum.find(form, &(&1["key"] == "place"))["label"] == "The group picks"
      assert "Where should we go?" in titles(page(build.id))

      ref =
        push(s, "set_build_facts", %{
          "build_id" => build.id,
          "place_vote" => false,
          "details" => %{"location" => %{"name" => "The park"}}
        })

      assert_reply ref, :ok, _, 2000
      refute "Where should we go?" in titles(page(build.id))
    end

    test "an answer can be taken back, and a create door's blank never clears one" do
      {user, build} = event()
      s = join(user)

      ref =
        push(s, "set_build_facts", %{
          "build_id" => build.id,
          "details" => %{"end_time" => "22:00", "plus_ones_max" => 0, "location" => %{"name" => "Sam's", "address" => "42 Elm St"}}
        })

      assert_reply ref, :ok, _, 2000
      b = Sandbox.get_build!(build.id)
      assert b.end_time == "22:00" and b.plus_ones_max == 0

      # Blank values are dropped, exactly as on the create doors.
      ref = push(s, "set_build_facts", %{"build_id" => build.id, "details" => %{"end_time" => ""}})
      assert_reply ref, :ok, _, 2000
      assert Sandbox.get_build!(build.id).end_time == "22:00"

      ref = push(s, "set_build_facts", %{"build_id" => build.id, "clear" => ["end_time", "plus_ones_max", "address"]})
      assert_reply ref, :ok, _, 2000
      b = Sandbox.get_build!(build.id)
      assert b.end_time == nil and b.plus_ones_max == nil
      assert b.location == %{"name" => "Sam's"}
    end

    test "Runs until on a repeat keeps its cadence, even when the client sends none" do
      {user, build} = event()
      Sandbox.set_lifecycle(build.id, "recurring", "weekly:wed")
      s = join(user)

      ref =
        push(s, "set_build_facts", %{
          "build_id" => build.id,
          "time_shape" => %{"lifecycle" => "recurring", "ends_on" => "2031-06-01"}
        })

      assert_reply ref, :ok, _, 2000
      b = Sandbox.get_build!(build.id)
      assert b.lifecycle == "recurring"
      assert b.lifecycle_param == "weekly:wed"
      assert b.lifecycle_end == "2031-06-01"
    end

    # The owner, Sep 26 2026: "the date didn't update". Make it yours and the
    # desk's details row write through this door with the event open beside
    # them, and the event screen only repaints on these two messages – the
    # ones Settings' own writes send.
    test "a new day reaches every open screen of the event, not just the chip that sent it" do
      {user, build} = event()
      Sandbox.set_lifecycle(build.id, "dated", "2031-10-31")
      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build.id}")
      s = join(user)

      ref = push(s, "set_build_facts", %{"build_id" => build.id, "time_shape" => %{"lifecycle" => "dated", "param" => "2031-10-30"}})
      assert_reply ref, :ok, _, 2000

      assert_receive {:lifecycle_changed, %{lifecycle_param: "2031-10-30"}}, 1000
      assert_receive {:details_changed, %{lifecycle_param: "2031-10-30"}}, 1000
    end

    test "un-picking a vote people answered comes back as a question, not a write" do
      {user, build} = event()
      s = join(user)

      ref = push(s, "set_build_facts", %{"build_id" => build.id, "time_shape" => %{"lifecycle" => "tbd"}})
      assert_reply ref, :ok, _, 2000

      poll = page(build.id)["screens"]["home"]["children"] |> Enum.at(1) |> Map.fetch!("children") |> hd()
      :ok = Collections.insert(build.id, poll["collection"], %{"id" => "v1", "date" => "2031-06-01"})

      dated = %{"build_id" => build.id, "time_shape" => %{"lifecycle" => "dated", "param" => "2031-06-01"}}
      ref = push(s, "set_build_facts", dated)
      assert_reply ref, :error, %{code: "votes_cast", kind: "day", votes: 1}, 2000
      assert Sandbox.get_build!(build.id).lifecycle == "tbd"

      ref = push(s, "set_build_facts", Map.put(dated, "confirm_retract", true))
      assert_reply ref, :ok, _, 2000
      assert Sandbox.get_build!(build.id).lifecycle == "dated"
      refute "When are we doing this?" in titles(page(build.id))
    end
  end

  describe "Event details and the catalog (set_group_picks, through a real BuildChannel)" do
    import Phoenix.ChannelTest
    @endpoint AutogenesisWeb.Endpoint

    defp join_build(user, build) do
      {:ok, _, socket} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{user.id}", %{user_id: user.id})
        |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

      socket
    end

    test "the day: a dated event becomes the group's, then back to a day the host picks" do
      {user, build} = event()
      Sandbox.set_lifecycle(build.id, "dated", "2031-06-01")
      s = join_build(user, build)

      ref = push(s, "set_group_picks", %{"day" => true})
      assert_reply ref, :ok, %{"build" => detail}, 3000
      assert detail["lifecycle"] == "tbd"
      assert "When are we doing this?" in titles(page(build.id))

      # Back to decided needs the day itself.
      ref = push(s, "set_group_picks", %{"day" => false})
      assert_reply ref, :error, %{message: "Pick the day first."}, 3000

      ref = push(s, "set_group_picks", %{"day" => false, "date" => "2031-07-04"})
      assert_reply ref, :ok, %{"build" => detail}, 3000
      assert detail["lifecycle"] == "dated"
      refute "When are we doing this?" in titles(page(build.id))
    end

    test "a repeat is asked which NIGHT, not which day" do
      {user, build} = event()
      Sandbox.set_lifecycle(build.id, "recurring", "weekly:wed")
      s = join_build(user, build)

      ref = push(s, "set_group_picks", %{"day" => true})
      assert_reply ref, :ok, _, 3000
      assert Sandbox.get_build!(build.id).lifecycle_param == "recurring"
      assert "Which night works every time?" in titles(page(build.id))
    end

    test "the place: a named place is cleared, the vote lands, and a vote with answers asks first" do
      {user, build} = event()
      Sandbox.set_event_details(build.id, %{"location" => %{"name" => "Sam's"}})
      s = join_build(user, build)

      ref = push(s, "set_group_picks", %{"place" => true})
      assert_reply ref, :ok, %{"build" => detail}, 3000
      assert detail["place_vote"] == true
      assert Sandbox.get_build!(build.id).location in [nil, %{}]
      assert "Where should we go?" in titles(page(build.id))

      # The place vote is a PlaceVote (owner, Sep 25 2026): its rows are one
      # collection the platform writes – a place put up, then a vote.
      [votes] = Autogenesis.PlaceVote.collections(page(build.id))
      :ok = Collections.insert(build.id, votes, %{"id" => "v1", "kind" => "vote", "option" => "p1", "voter_key" => "1:vote"})

      ref = push(s, "set_group_picks", %{"place" => false})
      assert_reply ref, :error, %{code: "votes_cast", kind: "place", votes: 1}, 3000
      assert "Where should we go?" in titles(page(build.id))

      ref = push(s, "set_group_picks", %{"place" => false, "confirm_retract" => true})
      assert_reply ref, :ok, _, 3000
      refute "Where should we go?" in titles(page(build.id))
    end

    # COMPONENT-CONTRACT-PLAN §3b: the place vote beside an ordinary poll. The
    # lock-in names its vote, and only the place vote can settle the place –
    # since Sep 25 2026 that is the PlaceVote's own lock-in (`place_vote_lock`).
    test "the lock-in names its vote: a film poll cannot become the venue, the place vote can" do
      {user, build} = event()
      s = join_build(user, build)

      ref = push(s, "set_group_picks", %{"place" => true})
      assert_reply ref, :ok, _, 3000

      # A second vote on the same page – the film – added by hand, beside it.
      {:ok, next} = Autogenesis.Builds.Draft.apply_node_op(page(build.id), "insert", ["screens", "home", "children", 3], "poll", %{})
      Sandbox.update_build(build, %{raw_code: Jason.encode!(next)})
      [film] = page(build.id)["poll"]
      assert film["settles"] == nil
      [place] = Autogenesis.PlaceVote.collections(page(build.id))

      :ok = Collections.insert(build.id, place, %{"id" => "p1", "kind" => "option", "place" => "The Anchor", "address" => "12 Pier Rd"})
      :ok = Collections.insert(build.id, film["source"], %{"id" => "f1", "label" => "Jaws"})

      # The film poll is not a place vote, by either door.
      ref = push(s, "place_vote_lock", %{"collection" => film["source"], "option" => "f1"})
      assert_reply ref, :error, %{message: msg}, 3000
      assert msg =~ "no place vote with that name"

      ref = push(s, "poll_lock", %{"option" => "f1", "poll" => film["source"]})
      assert_reply ref, :error, %{message: msg}, 3000
      assert msg =~ "doesn't settle the place"

      ref = push(s, "place_vote_lock", %{"collection" => place})
      assert_reply ref, :error, %{message: "collection and option required"}, 3000
      assert Sandbox.get_build!(build.id).location in [nil, %{}]

      ref = push(s, "place_vote_lock", %{"collection" => place, "option" => "p1"})
      assert_reply ref, :ok, %{"venue" => "The Anchor"}, 3000
      assert %{"name" => "The Anchor"} = Sandbox.get_build!(build.id).location

      # The place is settled, so the platform's place vote comes off – and the
      # film poll, which was never the platform's, stays.
      assert Autogenesis.PlaceVote.collections(page(build.id)) == []
      assert [%{"source" => source}] = page(build.id)["poll"]
      assert source == film["source"]
    end
  end

  describe "version history protects the page, not the facts (select_version and the lock-ins)" do
    import Phoenix.ChannelTest
    @endpoint AutogenesisWeb.Endpoint

    defp join_history(user, build) do
      {:ok, _, socket} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{user.id}", %{user_id: user.id})
        |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

      socket
    end

    # v1 the original page, v2 "Added a vote on the day", v3 "Removed the vote
    # on the day" once a date is set.
    defp voted_then_dated do
      {user, build} = event()
      Sandbox.set_lifecycle(build.id, "tbd", nil)
      :ok = GroupPicks.sync(build.id, user.id)
      Sandbox.set_lifecycle(build.id, "dated", "2031-06-01")
      :ok = GroupPicks.sync(build.id, user.id)
      assert Sandbox.count_app_versions_for_build(build.id) == 3
      {user, build}
    end

    test "restoring a version from before the date was set does not bring the vote back, and lands on that version" do
      {user, build} = voted_then_dated()
      s = join_history(user, build)

      ref = push(s, "select_version", %{"index" => 1})
      assert_reply ref, :ok, %{ast: ast, index: 1}, 3000

      refute "When are we doing this?" in titles(ast)
      assert titles(page(build.id)) == [nil, "Who's in"]
      assert Sandbox.count_app_versions_for_build(build.id) == 3
    end

    test "undoing the version that placed an owed vote puts it back, and the record follows the tree" do
      {user, build} = event()
      Sandbox.set_lifecycle(build.id, "tbd", nil)
      :ok = GroupPicks.sync(build.id, user.id)
      s = join_history(user, build)

      ref = push(s, "select_version", %{"index" => 0})
      assert_reply ref, :ok, %{index: 0}, 3000
      assert titles(page(build.id)) == [nil, "When are we doing this?", "Who's in"]
      assert Sandbox.count_app_versions_for_build(build.id) == 2

      # The rebuilt record describes THIS section, so settling the day takes it off.
      Sandbox.set_lifecycle(build.id, "dated", "2031-06-01")
      assert :ok = GroupPicks.sync(build.id, user.id)
      assert titles(page(build.id)) == [nil, "Who's in"]
    end

    test "in edit mode, the pick is staged reconciled and the live page is untouched" do
      {user, build} = voted_then_dated()
      live = Sandbox.get_build!(build.id).raw_code
      s = join_history(user, build)
      # Edit mode (UX-AUDIT-11: a draft existing is not the owner editing).
      assert_reply push(s, "draft_start", %{}), :ok, _, 3000

      ref = push(s, "select_version", %{"index" => 1})
      assert_reply ref, :ok, %{index: 1, draft: true}, 3000

      draft = Jason.decode!(Autogenesis.Builds.Draft.ast_json(Autogenesis.Builds.Draft.get(build.id)))
      assert titles(draft) == [nil, "Who's in"]
      assert Sandbox.get_build!(build.id).raw_code == live
    end

    test "locking in the date takes our vote off even though people voted" do
      {user, build} = event()
      Sandbox.set_lifecycle(build.id, "tbd", nil)
      :ok = GroupPicks.sync(build.id, user.id)

      poll = page(build.id)["screens"]["home"]["children"] |> Enum.at(1) |> Map.fetch!("children") |> hd()
      :ok = Collections.insert(build.id, poll["collection"], %{"id" => "v1", "date" => "2031-06-01", "user_id" => "#{user.id}"})

      s = join_history(user, build)
      ref = push(s, "date_poll_lock", %{"date" => "2031-06-01"})
      assert_reply ref, :ok, %{"lifecycle" => "dated"}, 3000

      assert titles(page(build.id)) == [nil, "Who's in"]
    end
  end

  test "a page generated while the host switched to the group picks gets its vote at persist" do
    {_user, build} = event()
    Sandbox.set_lifecycle(build.id, "tbd", "recurring")

    out = GroupPicks.ensure_generated(build.id, @ast) |> Jason.decode!()
    assert "Which night works every time?" in titles(out)
  end
end
