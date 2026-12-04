defmodule AutogenesisWeb.SaveRuleTest do
  @moduledoc """
  UX-AUDIT-11 H1/H2 (owner, Sep 24 2026) – ONE RULE FOR THE EVENT'S PAGE.

  Nothing on the page is live until saved, whichever door the change came
  through. Event settings and the host USING their event (the song, the
  open/closed sign, "currently", a video) stay live – they are not edits. And
  outside edit mode the owner sees the live event, the same one guests see:
  a draft existing (one of Mimi's ideas, a card tapped on the desk) is not the
  owner editing.

  The bug this pins: one of Mimi's ideas waiting on the desk opened a draft,
  and from then on everything the host did on their own event was quietly
  held back from guests while the host's own screen showed it as done.
  """
  use ExUnit.Case
  import Phoenix.ChannelTest

  alias Autogenesis.Sandbox
  alias Autogenesis.Builds.Draft
  alias AutogenesisWeb.BuildChannel.Writes

  @endpoint AutogenesisWeb.Endpoint

  @raw ~s({"initial_screen":"home","state":{"song":"old.mp3"},"actions":{},"screens":{"home":{"type":"Page","nid":"p1","children":[{"type":"Text","nid":"t1","content":"Hi"}]}}})
  @drafted ~s({"initial_screen":"home","state":{"song":"old.mp3"},"actions":{},"screens":{"home":{"type":"Page","nid":"p1","children":[{"type":"Text","nid":"t1","content":"Hi"},{"type":"Guestbook","nid":"g1"}]}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)

    n = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, user} = Autogenesis.Accounts.register_user(%{email: "saverule-#{n}@example.com"})
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: @raw, owner_id: user.id, title: "Picnic"})

    %{build: build, user: user}
  end

  defp join_owner(user, build) do
    {:ok, reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

    {reply, socket}
  end

  # One of Mimi's ideas, waiting in the draft (what AdditionRunner leaves).
  defp idea_waiting(build) do
    Draft.start(build.id)
    Draft.put_ast(build.id, @drafted, "addition")
    Draft.note_waiting(build.id, "A guestbook")
  end

  defp live_state(build), do: Writes.read_app_state(build.id, "internal") || %{}

  test "outside edit mode the owner joins onto the LIVE event, told a draft is waiting", %{build: build, user: user} do
    idea_waiting(build)
    {reply, _socket} = join_owner(user, build)

    refute Jason.encode!(reply.ast) =~ "Guestbook", "the owner's screen showed a change guests do not have"
    assert %{"has_changes" => true, "waiting" => ["A guestbook"]} = reply.draft
  end

  test "opening edit mode brings the waiting draft onto the screen", %{build: build, user: user} do
    idea_waiting(build)
    {_reply, socket} = join_owner(user, build)

    ref = push(socket, "draft_start", %{})
    assert_reply ref, :ok, %{ast: ast, has_changes: true}, 2000
    assert Jason.encode!(ast) =~ "Guestbook"
  end

  test "the host using their event goes live while an idea waits – it is not an edit", %{build: build, user: user} do
    idea_waiting(build)
    {_reply, socket} = join_owner(user, build)

    ref = push(socket, "update_owner_field", %{"key" => "song", "value" => "new.mp3"})
    assert_reply ref, :ok, %{state: %{"song" => "new.mp3"}}, 2000
    assert live_state(build)["song"] == "new.mp3", "held back from guests"

    # Discarding Mimi's idea no longer takes the host's own change with it.
    assert_reply push(socket, "discard_draft", %{}), :ok, _, 2000
    assert live_state(build)["song"] == "new.mp3"
  end

  test "in edit mode the same write waits for Save, as everything there does", %{build: build, user: user} do
    {_reply, socket} = join_owner(user, build)
    assert_reply push(socket, "draft_start", %{}), :ok, _, 2000

    ref = push(socket, "update_owner_field", %{"key" => "song", "value" => "new.mp3"})
    assert_reply ref, :ok, %{draft: %{"has_changes" => true}}, 2000
    refute live_state(build)["song"] == "new.mp3"

    assert_reply push(socket, "publish_draft", %{}), :ok, %{published: true}, 2000
    assert live_state(build)["song"] == "new.mp3"
  end

  # THE HOST'S TYPED WORDS (walk, Journeys 12–13): a bound inline editor
  # saves through its own update_state, which used to go live mid-session –
  # half of what a host typed was public before Save.
  @words ~s({"initial_screen":"home","state":{"event_name":"Picnic","pitch":"Old words"},"actions":{},"screens":{"home":{"type":"Page","nid":"p1","children":[{"type":"EditInline","nid":"e1","bind":"$state.event_name"},{"type":"EditInline","nid":"e2","bind":"$state.pitch"}]}}})

  defp words_build(user) do
    raw = @words |> Jason.decode!() |> Autogenesis.AstRepair.Navigation.synthesize_editinline_saves() |> Jason.encode!()
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: raw, owner_id: user.id, title: "Picnic"})
    build
  end

  test "in edit mode a host's typed words wait for Save; the headline renames the event it named", %{user: user} do
    build = words_build(user)
    {_reply, socket} = join_owner(user, build)
    assert_reply push(socket, "draft_start", %{}), :ok, _, 2000

    ref = push(socket, "dispatch_action", %{"action_id" => "edit_pitch", "payload" => %{"value" => "New words"}})
    assert_reply ref, :ok, %{draft: %{"has_changes" => true}, state: %{"pitch" => "New words"}}, 2000
    refute live_state(build)["pitch"] == "New words", "went public before Save"

    ref = push(socket, "dispatch_action", %{"action_id" => "edit_event_name", "payload" => %{"value" => "Jess & Theo's Picnic"}})
    assert_reply ref, :ok, %{draft: %{"has_changes" => true}}, 2000
    assert Sandbox.get_build!(build.id).title == "Picnic"

    assert_reply push(socket, "publish_draft", %{}), :ok, %{published: true}, 2000
    assert live_state(build)["pitch"] == "New words"
    assert live_state(build)["event_name"] == "Jess & Theo's Picnic"
    assert Sandbox.get_build!(build.id).title == "Jess & Theo's Picnic", "the headline was the name, so it renames the event"
  end

  test "a headline the host already made their own leaves the name alone", %{user: user} do
    build = words_build(user)
    {:ok, _} = Sandbox.update_build(build, %{title: "Summer picnic"})
    {_reply, socket} = join_owner(user, build)

    # Outside edit mode: live at once, and no rename – the two had parted.
    ref = push(socket, "dispatch_action", %{"action_id" => "edit_event_name", "payload" => %{"value" => "The big one"}})
    assert_reply ref, :ok, _, 2000
    assert live_state(build)["event_name"] == "The big one"
    assert Sandbox.get_build!(build.id).title == "Summer picnic"
  end

  test "a gallery clone opens on its own name, and a rename carries the headline", %{user: user} do
    template = %{"title" => "Launch Party", "icon" => "🚀", "ast" => Jason.decode!(@words) |> put_in(["state", "event_name"], "Launch Night")}
    {:ok, clone} = Sandbox.clone_template_to_build(template, user.id, %{}, title: "Brasa")
    assert clone |> Map.get(:raw_code) |> Jason.decode!() |> get_in(["state", "event_name"]) == "Brasa"

    {:ok, _} = Autogenesis.Builds.save_title(clone.id, "Brasa – Opening Night", nil, user.id)
    assert Autogenesis.Headline.live(clone.id) == "Brasa – Opening Night"
  end

  test "a draft change reaches only the screen in edit mode", %{build: build, user: user} do
    {_r1, editing} = join_owner(user, build)
    {_r2, _elsewhere} = join_owner(user, build)
    assert_reply push(editing, "draft_start", %{}), :ok, _, 2000

    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "build_#{build.id}",
      {:draft_changed, %{build: build, ast: %{"x" => 1}}}
    )

    # Two sockets, one mailbox: exactly one draft push arrives.
    assert_push "draft_updated", %{ast: %{"x" => 1}}, 2000
    refute_push "draft_updated", _, 300
  end

  test "picking a drawing waits too, and Save keeps the pick over a colour held from before", %{build: build, user: user} do
    [held, pick | _] =
      build
      |> AutogenesisWeb.BuildChannel.Hosting.bank_brief()
      |> Autogenesis.Motif.Bank.shortlist(4)

    {_reply, socket} = join_owner(user, build)
    assert_reply push(socket, "draft_start", %{}), :ok, _, 2000

    # A recolour of another drawing, already held in the draft.
    Draft.put_look(build.id, %{"motif" => held})

    ref = push(socket, "pick_motif", %{"id" => pick["id"]})
    assert_reply ref, :ok, %{"staged" => true}, 2000
    refute (Sandbox.get_build!(build.id).motif || %{})["id"] == pick["id"], "the pick went live before Save"

    assert_reply push(socket, "publish_draft", %{}), :ok, _, 2000
    assert Sandbox.get_build!(build.id).motif["id"] == pick["id"], "Save put the old drawing back"
  end

  test "the desk row names everything that waits", %{build: build, user: user} do
    idea_waiting(build)
    Draft.note_waiting(build.id, "The picture's height")

    row = Enum.find(Autogenesis.EventBrief.desk(build.id, viewer: user.id)["rows"], &(&1["id"] == "unpublished"))

    assert row["title"] == "A guestbook and the picture's height are waiting in your edits"
  end

  test "the names read as one sentence" do
    assert Autogenesis.EventBrief.named(["A guestbook"]) == "A guestbook"
    assert Autogenesis.EventBrief.named(["A guestbook", "New artwork"]) == "A guestbook and new artwork"
    assert Autogenesis.EventBrief.named(["A guestbook", "New artwork", "A saved look", "The artwork's style"]) ==
             "A guestbook, new artwork and 2 more"
  end
end
