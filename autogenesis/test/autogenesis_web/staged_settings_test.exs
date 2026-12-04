defmodule AutogenesisWeb.StagedSettingsTest do
  @moduledoc """
  ONE-PANEL-PLAN §4/§5 – the event's settings wait for Save.

  Make it yours, edit mode and Settings are one panel, and everything in it
  waits for Save. Settings keeps its own writers: while the panel is open (or
  a desk card asks) a settings call is checked, kept in the draft as the call
  it was, drawn on the host's own screen as it would leave the event, and run
  through the same handler at Save. Nothing here is live until then – and
  Preview and Guest view show it before it is.

  These run the REAL channel handlers over a real socket; the saved row is
  read back from the database, so a call that wrote early, or never wrote,
  fails here.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Sandbox}
  alias Autogenesis.Builds.Draft
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.{Preview, StagedSettings}

  @raw Jason.encode!(%{
         "initial_screen" => "home",
         "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Heading", "text" => "Dinner"}]}},
         "state" => %{"count" => 0},
         "actions" => %{}
       })

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = user("owner")
    {:ok, build} = Sandbox.create_build(%{prompt: "dinner", raw_code: @raw, owner_id: owner.id, title: "Dinner"})
    day = Date.utc_today() |> Date.add(10) |> Date.to_iso8601()
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", day)

    %{owner: owner, build: Sandbox.get_build!(build.id), day: day}
  end

  defp user(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email: "staged-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp build_socket(u, build) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{u.id}", %{user_id: u.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    socket
  end

  # The panel is open: an edit session on this screen.
  defp panel(owner, build) do
    socket = build_socket(owner, build)
    assert_reply push(socket, "draft_start", %{}), :ok, _
    socket
  end

  defp saved(build), do: Sandbox.get_build!(build.id)
  # The page the host is editing: the draft's, or the saved one while the
  # draft holds no page of its own.
  defp draft_ast(build), do: (Draft.ast_json(Draft.get(build.id)) || saved(build).raw_code) |> Jason.decode!()

  # The nids of the platform's vote sections on a page, in order.
  defp poll_sections(ast), do: ast |> Autogenesis.GroupPicks.platform_votes() |> Enum.map(fn {_kind, node} -> node["nid"] end)
  defp later(n), do: Date.utc_today() |> Date.add(n) |> Date.to_iso8601()

  describe "in the panel, a settings save waits for Save" do
    test "the details: checked, held, shown to the host, written at Save", %{owner: owner, build: build} do
      socket = panel(owner, build)

      ref = push(socket, "set_event_details", %{"details" => %{"capacity" => "24", "photo_drop" => false}})
      assert_reply ref, :ok, %{"staged" => true, "build" => shown, "lines" => lines}

      # The host's own screen draws it…
      assert shown["details"]["capacity"] == 24
      assert Enum.any?(lines, &(&1["label"] == "Spots"))
      assert Enum.any?(lines, &(&1["label"] == "Guests' photos" and &1["to"] == "Off"))
      # …and nothing is live.
      assert saved(build).capacity == nil
      assert saved(build).photo_drop != false
      assert Draft.has_changes?(Draft.get(build.id))

      assert_reply push(socket, "publish_draft", %{}), :ok, %{published: true} = reply
      assert saved(build).capacity == 24
      assert saved(build).photo_drop == false
      assert Enum.any?(reply["settings_lines"], &(&1["label"] == "Spots"))
      assert Draft.settings(Draft.get(build.id)) == []
    end

    test "a refused save is refused at the tap, not at Save", %{owner: owner, build: build} do
      socket = panel(owner, build)
      ref = push(socket, "set_event_details", %{"details" => %{"guest_privacy" => "nobody"}})
      assert_reply ref, :error, %{code: "invalid"}
      assert Draft.settings(Draft.get(build.id)) == []
    end

    test "the day moves on the host's screen only, until Save", %{owner: owner, build: build, day: day} do
      socket = panel(owner, build)
      to = later(20)

      assert_reply push(socket, "set_when", %{"date" => to}), :ok, %{"staged" => true, "build" => shown}
      assert shown["lifecycle_param"] == to
      assert saved(build).lifecycle_param == day

      # Another screen of the event – a guest's, or the host's outside the
      # panel – still has the saved day.
      other = build_socket(owner, build)
      assert_reply push(other, "set_event_details", %{"details" => %{"arrival_note" => "Side gate"}}), :ok, %{"build" => live}
      assert live["lifecycle_param"] == day

      assert_reply push(socket, "publish_draft", %{}), :ok, %{published: true}
      assert saved(build).lifecycle_param == to
    end

    # WALK-LOG Journey 31: the trip's last day was judged against the SAVED
    # first day, not the one just picked in the panel – "Pick the first day
    # before the last one", and Save published a one-day trip.
    test "a last day is judged against the first day waiting in the panel", %{owner: owner, build: build} do
      socket = panel(owner, build)
      first = later(3)
      last = later(5)

      assert_reply push(socket, "set_when", %{"date" => first}), :ok, %{"staged" => true}
      assert_reply push(socket, "set_when", %{"ends_on" => last}), :ok, %{"staged" => true}

      assert_reply push(socket, "publish_draft", %{}), :ok, %{published: true}
      assert {saved(build).lifecycle_param, saved(build).lifecycle_end} == {first, last}
    end

    test "undo takes a waiting setting back; Discard drops them all", %{owner: owner, build: build} do
      socket = panel(owner, build)

      assert_reply push(socket, "set_event_details", %{"details" => %{"capacity" => "8"}}), :ok, _
      assert_reply push(socket, "rsvp_close", %{}), :ok, %{"staged" => true}
      assert length(Draft.settings(Draft.get(build.id))) == 2

      assert_reply push(socket, "draft_undo", %{}), :ok, %{build: after_undo}
      assert after_undo["details"]["rsvp_closed"] == false
      assert length(Draft.settings(Draft.get(build.id))) == 1

      assert_reply push(socket, "discard_draft", %{}), :ok, _
      assert Draft.settings(Draft.get(build.id)) == []
      assert saved(build).capacity == nil
      refute saved(build).rsvp_closed
    end

    test "closing RSVPs waits too, and Save closes them", %{owner: owner, build: build} do
      socket = panel(owner, build)
      assert_reply push(socket, "rsvp_close", %{}), :ok, %{"staged" => true, "build" => shown}
      assert shown["details"]["rsvp_closed"] == true
      refute saved(build).rsvp_closed

      assert_reply push(socket, "publish_draft", %{}), :ok, _
      assert saved(build).rsvp_closed
    end

    test "the group picks the day: held, then written with the vote", %{owner: owner, build: build} do
      socket = panel(owner, build)
      assert_reply push(socket, "set_group_picks", %{"day" => true}), :ok, %{"staged" => true, "build" => shown}
      assert shown["lifecycle"] == "tbd"
      assert saved(build).lifecycle == "dated"

      assert_reply push(socket, "publish_draft", %{}), :ok, _
      assert saved(build).lifecycle == "tbd"
    end

    test "the vote is on the host's draft at once, and Save ships that one vote", %{owner: owner, build: build} do
      socket = panel(owner, build)
      assert_reply push(socket, "set_group_picks", %{"day" => true}), :ok, %{"staged" => true}

      # The draft has it, drawn for the host now…
      assert_push "draft_updated", %{ast: pushed}
      assert [nid] = poll_sections(pushed)
      assert String.starts_with?(nid, "gp_day_")
      assert poll_sections(draft_ast(build)) == [nid]
      # …and the live page does not.
      assert poll_sections(Jason.decode!(saved(build).raw_code)) == []

      assert_reply push(socket, "publish_draft", %{}), :ok, _
      # One vote, the very one the host saw, and the platform knows it as its own.
      assert poll_sections(Jason.decode!(saved(build).raw_code)) == [nid]
      assert %{"inserted" => %{"day" => %{"nid" => ^nid}}} = Autogenesis.Sandbox.Store.get_raw(build.id, "group_picks")
    end

    test "undo takes the waiting vote off the draft with its setting", %{owner: owner, build: build} do
      socket = panel(owner, build)
      assert_reply push(socket, "set_group_picks", %{"place" => true}), :ok, %{"staged" => true}
      assert Autogenesis.PlaceVote.present?(draft_ast(build))

      assert_reply push(socket, "draft_undo", %{}), :ok, _
      assert Draft.settings(Draft.get(build.id)) == []
      refute Autogenesis.PlaceVote.present?(draft_ast(build))
    end

    for role <- [:owner, :cohost] do
      test "a #{role}'s Details refresh follows a published rename and preserves a staged name", %{owner: owner, build: build} do
        actor =
          case unquote(role) do
            :owner -> owner
            :cohost ->
              cohost = user("cohost")
              :ok = Sandbox.add_member(build, cohost.id, "invite")
              {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)
              cohost
          end

        socket = panel(actor, build)
        {:ok, %{active_build: renamed}} = Autogenesis.Builds.save_title(build.id, "Supper at six", build, actor.id)
        send(socket.channel_pid, {:title_changed, renamed})
        assert_push "title_changed", %{build: pushed}
        name = Enum.find(pushed["setup_facts"], &(&1["key"] == "name"))
        assert %{"value" => "Supper at six", "label" => "Supper at six"} = name

        assert_reply push(socket, "get_state", %{}), :ok, %{build: clean, draft: %{"has_changes" => false}}
        assert name == Enum.find(clean["setup_facts"], &(&1["key"] == "name"))
        assert_reply push(socket, "stage_build_facts", %{"name" => "My unsaved name"}), :ok, _
        assert_reply push(socket, "get_state", %{}), :ok, %{build: editing, draft: %{"has_changes" => true}}
        assert %{"value" => "My unsaved name", "label" => "My unsaved name"} =
                 Enum.find(editing["setup_facts"], &(&1["key"] == "name"))
        assert saved(build).title == "Supper at six"

        other_tab = build_socket(actor, build)
        assert_reply push(other_tab, "get_state", %{}), :ok, %{build: outside}
        refute Map.has_key?(outside, "setup_facts")
        assert_reply push(other_tab, "draft_start", %{}), :ok, %{build: reopened, draft: %{"has_changes" => true}}
        assert %{"value" => "My unsaved name", "label" => "My unsaved name"} =
                 Enum.find(reopened["setup_facts"], &(&1["key"] == "name"))

        {:ok, anon} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
        {:ok, _, guest} = subscribe_and_join(anon, BuildChannel, "build:#{build.id}", %{"share_token" => build.share_token})
        assert_reply push(guest, "get_state", %{}), :ok, %{build: public}
        refute Map.has_key?(public, "setup_facts")
      end
    end

    test "the Name chip: held, shown on the host's screen, renamed at Save", %{owner: owner, build: build} do
      socket = panel(owner, build)

      ref = push(socket, "stage_build_facts", %{"name" => "Dinner at Rosa's"})
      assert_reply ref, :ok, %{"staged" => true, "build" => shown, "lines" => lines}
      assert %{"label" => "Dinner at Rosa's"} = Enum.find(shown["setup_facts"], &(&1["key"] == "name"))
      assert %{"from" => "Dinner", "to" => "Dinner at Rosa's"} = Enum.find(lines, &(&1["label"] == "Name"))
      assert saved(build).title == "Dinner"

      assert_reply push(socket, "publish_draft", %{}), :ok, _, 2000
      assert saved(build).title == "Dinner at Rosa's"
    end

    test "a setting that owes no new vote leaves the draft's page alone", %{owner: owner, build: build} do
      socket = panel(owner, build)
      assert_reply push(socket, "set_event_details", %{"details" => %{"capacity" => "10"}}), :ok, _
      assert Draft.ast_json(Draft.get(build.id)) == nil
    end

    test "a fact change waits in the draft's facts, the edit box's own staging", %{owner: owner, build: build, day: day} do
      socket = panel(owner, build)
      to = later(30)

      assert_reply push(socket, "apply_fact_change", %{"change" => %{"date" => to}, "door" => "settings"}), :ok, %{"staged" => true, "build" => shown}
      assert shown["lifecycle_param"] == to
      assert Draft.facts(Draft.get(build.id)) == %{"date" => to}
      assert saved(build).lifecycle_param == day

      assert_reply push(socket, "publish_draft", %{}), :ok, _
      assert saved(build).lifecycle_param == to
    end

    test "Make it yours' chips hold too, on the event's channel", %{owner: owner, build: build} do
      socket = panel(owner, build)

      ref = push(socket, "stage_build_facts", %{"details" => %{"location" => %{"name" => "Rosa's"}}})
      assert_reply ref, :ok, %{"staged" => true, "build" => shown}
      assert get_in(shown, ["details", "location", "name"]) == "Rosa's"
      # The chip itself reads the staged event – "What Mimi read" says Rosa's.
      assert %{"label" => "Rosa's"} = Enum.find(shown["setup_facts"], &(&1["key"] == "place"))
      assert saved(build).location in [nil, %{}]

      assert_reply push(socket, "publish_draft", %{}), :ok, _
      assert get_in(saved(build).location, ["name"]) == "Rosa's"
    end
  end

  describe "outside the panel" do
    test "Settings writes at once, as it always has", %{owner: owner, build: build} do
      socket = build_socket(owner, build)
      assert_reply push(socket, "set_event_details", %{"details" => %{"capacity" => "12"}}), :ok, reply
      refute Map.has_key?(reply, "staged")
      assert saved(build).capacity == 12
    end

    test "a desk card asks to stage: it waits, and the host keeps the live event", %{owner: owner, build: build} do
      socket = build_socket(owner, build)

      ref = push(socket, "set_event_details", %{"details" => %{"capacity" => "30"}, "stage" => true})
      assert_reply ref, :ok, %{"staged" => true, "build" => shown}
      # Not in edit mode: the host sees what guests see.
      assert shown["details"]["capacity"] == nil
      assert saved(build).capacity == nil
      assert Draft.settings(Draft.get(build.id)) != []
    end
  end

  describe "Save" do
    test "a call that cannot be written now stays waiting, and Save says why", %{owner: owner, build: build} do
      socket = panel(owner, build)
      assert_reply push(socket, "set_event_details", %{"details" => %{"capacity" => "9"}}), :ok, _
      # A call that no longer holds (as a day that passed while it waited).
      Draft.put_setting(build.id, "set_when", %{"date" => "not-a-date"})
      assert_reply push(socket, "set_event_details", %{"details" => %{"arrival_note" => "Knock"}}), :ok, _

      assert_reply push(socket, "publish_draft", %{}), :ok, reply
      assert %{"message" => "That isn't a date."} = reply["settings_error"]
      # What came before it is written; it, and what came after, still wait.
      assert saved(build).capacity == 9
      assert saved(build).arrival_note in [nil, ""]
      assert [%{"op" => "set_when"}, %{"op" => "set_event_details"}] = Draft.settings(Draft.get(build.id))
    end
  end

  describe "Preview and Guest view show the current edits" do
    test "the run is read off the edited event", %{owner: owner, build: build} do
      socket = panel(owner, build)
      to = later(40)
      assert_reply push(socket, "set_when", %{"date" => to}), :ok, _

      assert StagedSettings.as_edited(saved(build)).lifecycle_param == to
      assert_reply push(socket, "play_run", %{"door" => "edit_bar"}), :ok, %{"run" => run}, 5000
      assert run["available"]
      assert run["event_day"] == to
    end

    test "a Guest view pass from the panel draws the unsaved event", %{owner: owner, build: build} do
      socket = panel(owner, build)
      assert_reply push(socket, "set_event_details", %{"details" => %{"guest_privacy" => "rsvp"}}), :ok, _

      assert_reply push(socket, "guest_preview", %{"as" => "new"}), :ok, %{"token" => token, "differences" => diffs}
      assert "The address waits until guests answer" in diffs
      assert Preview.edited?(build.id, %{"preview" => token})
      assert Preview.event_for(build.id, %{"preview" => token}).guest_privacy == "rsvp"

      # Outside the panel the pass is for the saved event.
      outside = build_socket(owner, build)
      assert_reply push(outside, "guest_preview", %{"as" => "new"}), :ok, %{"token" => plain}
      refute Preview.edited?(build.id, %{"preview" => plain})
      assert Preview.event_for(build.id, %{"preview" => plain}).guest_privacy in [nil, "open"]
    end

    # Walk, Oct 1 2026: a host switched the look to dark and opened Guest view –
    # the dark page's light text stood on the saved page's light ground.
    test "Guest view's ground is the draft's, not the saved page's", %{owner: owner, build: build} do
      saved_bg = "https://example.com/saved.jpg"
      draft_bg = "https://example.com/draft.jpg"
      with_bg = fn url -> @raw |> Jason.decode!() |> Map.put("theme", %{"background_image" => url}) |> Jason.encode!() end

      {:ok, build} = build |> Ecto.Changeset.change(raw_code: with_bg.(saved_bg)) |> Repo.update()
      assert %{"url" => ^saved_bg} = AutogenesisWeb.ChannelSerializers.ground_map(build)

      socket = panel(owner, build)
      Draft.put_ast(build.id, with_bg.(draft_bg))
      assert_reply push(socket, "guest_preview", %{"as" => "new"}), :ok, %{"token" => token}

      stale = %{build: %{"ground" => AutogenesisWeb.ChannelSerializers.ground_map(build)}, ast: %{}, state: %{}}
      shown = Preview.with_edited_page(stale, build, %{"preview" => token})
      assert %{"kind" => "image", "url" => ^draft_bg} = shown.build["ground"]

      # A pass for the saved event keeps the saved page's ground.
      outside = build_socket(owner, build)
      assert_reply push(outside, "guest_preview", %{"as" => "new"}), :ok, %{"token" => plain}
      assert Preview.with_edited_page(stale, build, %{"preview" => plain}) == stale
    end
  end

  test "the lines name every setting that moves, in the host's words", %{build: build} do
    before = build
    after_ = %{build | chat_closed: true, share_with: "followers", plus_ones_max: 0}
    labels = StagedSettings.diff_lines(before, after_) |> Enum.map(& &1["label"])
    assert "Group chat" in labels
    assert "Where it's shown" in labels
    assert "Plus-ones" in labels
  end
end
