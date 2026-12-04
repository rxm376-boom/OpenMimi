defmodule Autogenesis.ChatModerationTest do
  @moduledoc """
  The event chat's DELETE and REPORT, and the direct-message twin.

  Two halves. The context half (`BuildMessages.delete/3`, `Moderation`) runs
  against synthetic build ids — the tables carry no FK to builds. The channel
  half (`BuildChannel.ChatModeration`) needs a real build, because it reads the
  owner and the co-hosts, and it is called with a bare socket rather than a
  joined channel: the handlers are one-line delegations, and the join fans out
  across processes this test has no business starting.

  Every DB fixture is unique ACROSS runs (`:auto` mode, rows outlive the run).
  """
  use ExUnit.Case

  alias Autogenesis.{BuildMessages, MessageReads, Messaging, Moderation, Repo, Sandbox, Watchers}
  alias Autogenesis.BuildMessages.Message
  alias Autogenesis.Messaging.DirectMessage
  alias Autogenesis.Moderation.ContentReport
  alias AutogenesisWeb.BuildChannel.ChatModeration

  import Ecto.Query

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp uniq,
    do: rem(System.os_time(:microsecond), 100_000_000) + System.unique_integer([:positive])

  defp fresh_id, do: -uniq()
  defp token(tag), do: "tok-#{tag}-#{uniq()}"

  defp guest_post(build_id, tok, body \\ "hello") do
    {:ok, m} = BuildMessages.create(build_id, {:participant, tok, "Guest"}, body)
    m
  end

  defp bodies(build_id, opts \\ []),
    do: BuildMessages.list(build_id, opts).messages |> Enum.map(& &1.body) |> Enum.sort()

  defp user!(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{email: "chatmod-#{tag}-#{uniq()}@example.com"})

    u
  end

  defp real_build! do
    owner = user!("owner")

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "supper",
        raw_code:
          ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}}),
        owner_id: owner.id,
        title: "Supper Club",
        icon: "🍝"
      })

    cohost = user!("cohost")
    :ok = Sandbox.add_member(build, cohost.id, "invite")
    {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

    %{build: build, owner: owner, cohost: cohost}
  end

  defp socket(build_id, assigns),
    do: %Phoenix.Socket{assigns: Map.merge(%{build_id: build_id}, assigns), transport_pid: self()}

  defp named_guest!(build_id, tag) do
    tok = token(tag)
    {:ok, _} = Autogenesis.Participants.upsert(build_id, tok, %{"name" => "Guest #{tag}"})
    tok
  end

  # ── delete ───────────────────────────────────────────────────────────────

  describe "who may delete" do
    test "the sender may take their own message back; a stranger may not" do
      b = fresh_id()
      mine = token("mine")
      m = guest_post(b, mine, "mine")

      assert BuildMessages.delete(b, m.id, {:member, token("stranger")}) == {:error, :forbidden}
      assert bodies(b) == ["mine"]

      assert {:ok, %Message{deleted_at: %NaiveDateTime{}, deleted_by: ^mine}} =
               BuildMessages.delete(b, m.id, {:member, mine})

      assert bodies(b) == []
    end

    test "a host may remove anyone's message, and Mimi's; nobody else can remove Mimi's" do
      b = fresh_id()
      guest = guest_post(b, token("g"), "guest line")
      {:ok, mimi} = BuildMessages.post_as_mimi(b, "mimi line")

      # "mimi" is the reserved sender key, so presenting it is not ownership.
      assert BuildMessages.delete(b, mimi.id, {:member, "mimi"}) == {:error, :forbidden}

      assert {:ok, _} = BuildMessages.delete(b, guest.id, {:host, "1"})
      assert {:ok, _} = BuildMessages.delete(b, mimi.id, {:host, "1"})
      assert bodies(b) == []
    end

    test "a message on another event, or one already gone, is not found" do
      b = fresh_id()
      tok = token("t")
      m = guest_post(b, tok)

      assert BuildMessages.delete(fresh_id(), m.id, {:host, "1"}) == {:error, :not_found}
      assert {:ok, _} = BuildMessages.delete(b, m.id, {:member, tok})
      assert BuildMessages.delete(b, m.id, {:member, tok}) == {:error, :not_found}
    end
  end

  describe "a soft delete" do
    test "keeps the row, leaves the list, and leaves the room's ledger alone" do
      b = fresh_id()
      marker = "rsvp:going:#{uniq()}"

      {:ok, room} =
        BuildMessages.post_as_mimi(b, "10 people are coming.",
          kind: BuildMessages.room_kind("rsvp"),
          meta: %{"marker" => marker}
        )

      since = DateTime.add(DateTime.utc_now(), -3600, :second)
      assert BuildMessages.room_count_since(b, since) == 1

      {:ok, _} = BuildMessages.delete(b, room.id, {:host, "1"})

      # The row is still there — the evidence a report needs.
      assert %Message{deleted_at: %NaiveDateTime{}} = Repo.get(Message, room.id)
      assert bodies(b) == []

      # THE DECISION: a removed room post was still said. If these flipped,
      # the room would re-announce the very line the host took down.
      assert BuildMessages.room_said?(b, marker)
      assert BuildMessages.room_count_since(b, since) == 1
    end

    test "is gone from the unread count" do
      b = fresh_id()
      reader = fresh_id()
      _a = guest_post(b, token("a"), "one")
      m2 = guest_post(b, token("b"), "two")

      assert MessageReads.unread_count(reader, b) == 2
      {:ok, _} = BuildMessages.delete(b, m2.id, {:host, "1"})
      assert MessageReads.unread_count(reader, b) == 1
      assert MessageReads.unread_counts(reader, [b]) == %{b => 1}
    end
  end

  # ── report (context) ───────────────────────────────────────────────────────

  describe "a report" do
    test "hides the message for the reporter only, and a second report is the same row" do
      b = fresh_id()
      reporter = fresh_id()
      other = fresh_id()
      m = guest_post(b, token("s"), "rude")
      _keep = guest_post(b, token("s2"), "fine")

      assert {:ok, r, :new} =
               Moderation.report_message(b, m, {:account, reporter}, reason: "harassment")

      assert r.status == "pending"
      assert r.excerpt == "rude"
      assert r.message_id == m.id
      assert r.reason == "harassment"
      assert is_nil(r.host_status)

      assert bodies(b, viewer: {:account, reporter}) == ["fine"]
      assert bodies(b, viewer: {:account, other}) == ["fine", "rude"]
      assert bodies(b) == ["fine", "rude"]

      assert {:ok, again, :existing} =
               Moderation.report_message(b, m, {:account, reporter}, reason: "spam")

      assert again.id == r.id

      count =
        Repo.aggregate(
          from(x in ContentReport, where: x.message_id == ^m.id and x.kind == "chat_message"),
          :count
        )

      assert count == 1
    end

    test "an old audio report with no message id does not empty the reporter's chat" do
      # NEGATIVE CONTROL for the NULL filter in `reported_ids_query/2`: SQL's
      # NOT IN over a set containing NULL is never true.
      b = fresh_id()
      reporter = fresh_id()
      {:ok, _} = Moderation.report(b, reporter, "audio", "https://example.com/clip.m4a")
      _ = guest_post(b, token("x"), "still here")

      assert bodies(b, viewer: {:account, reporter}) == ["still here"]
    end

    test "a guest reporter is stored by token, and hides by token" do
      b = fresh_id()
      guest = token("reporter")
      m = guest_post(b, token("s"), "spammy")

      assert {:ok, r, :new} = Moderation.report_message(b, m, {:participant, guest})
      assert r.reporter_token == guest
      assert is_nil(r.reporter_id)
      assert is_nil(r.reason)
      assert bodies(b, viewer: {:participant, guest}) == []
    end

    test "nobody reports their own words, and a reason is from the list or nothing" do
      b = fresh_id()
      tok = token("self")
      m = guest_post(b, tok)

      assert Moderation.report_message(b, m, {:participant, tok}) == {:error, :own_message}

      assert Moderation.report_message(b, m, {:participant, token("o")}, reason: "boring") ==
               {:error, :invalid_reason}
    end

    test "a host's message reaches the platform only; a guest's reaches the desk too" do
      # A MIRRORED PAIR: the same message shape, one flag apart.
      b = fresh_id()
      m1 = guest_post(b, token("s1"), "one")
      m2 = guest_post(b, token("s2"), "two")

      assert {:ok, %{host_status: "platform_only", status: "pending"}, :new} =
               Moderation.report_message(b, m1, {:account, fresh_id()}, host_authored: true)

      assert {:ok, %{host_status: nil, status: "pending"}, :new} =
               Moderation.report_message(b, m2, {:account, fresh_id()}, host_authored: false)

      assert Enum.map(Moderation.open_for_hosts(b), & &1.message_id) == [m2.id]
    end
  end

  describe "the hosts' desk" do
    test "the concern appears with its two answers, never names the reporter, and clears on Keep" do
      b = fresh_id()
      m = guest_post(b, token("s"), "you all suck")

      {:ok, _, :new} =
        Moderation.report_message(b, m, {:participant, token("r1")}, reason: "harassment")

      {:ok, _, :new} = Moderation.report_message(b, m, {:account, fresh_id()}, reason: "spam")

      [open] = Moderation.open_for_hosts(b)
      assert open.count == 2
      assert Enum.sort(open.reasons) == ["harassment", "spam"]

      c = Watchers.reported_messages(%{reported_messages: [open]}, %{id: b}, Date.utc_today())
      assert c.id == "reports:#{m.id}"
      assert c.family == "reports"
      assert c.proposal.kind == :report
      assert c.proposal.message_id == m.id
      assert Enum.map(c.proposal.options, & &1["value"]) == ["remove", "keep"]
      assert c.title == "2 people reported a message from Guest"
      assert c.detail =~ "you all suck"
      refute c.detail =~ "r1"

      # It rides through every phase — even a brand new event's desk.
      assert [%{family: "reports"}] =
               Autogenesis.EventBrief.visible_for_phase([c], "just_created")

      assert {:ok, 2} = Moderation.resolve_for_hosts(b, m.id, "kept")
      assert Moderation.open_for_hosts(b) == []

      assert Watchers.reported_messages(%{reported_messages: []}, %{id: b}, Date.utc_today()) ==
               nil

      # The platform queue is untouched by a host's decision.
      statuses =
        Repo.all(
          from(x in ContentReport,
            where: x.message_id == ^m.id,
            select: {x.status, x.host_status}
          )
        )

      assert Enum.uniq(statuses) == [{"pending", "kept"}]

      # And the message stays up.
      assert bodies(b) == ["you all suck"]
    end

    test "a deleted message leaves the desk" do
      b = fresh_id()
      tok = token("s")
      m = guest_post(b, tok)
      {:ok, _, :new} = Moderation.report_message(b, m, {:account, fresh_id()})
      assert length(Moderation.open_for_hosts(b)) == 1

      {:ok, _} = BuildMessages.delete(b, m.id, {:member, tok})
      assert Moderation.open_for_hosts(b) == []
    end
  end

  # ── the channel half ─────────────────────────────────────────────────────

  describe "the channel's handlers" do
    test "a co-host removes a guest's message and every open chat hears it" do
      %{build: build, cohost: cohost} = real_build!()
      tok = named_guest!(build.id, "g")
      m = guest_post(build.id, tok, "remove me")
      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build.id}")

      assert {:reply, {:ok, %{"id" => id}}, _} =
               ChatModeration.delete_message(
                 socket(build.id, %{user_id: cohost.id}),
                 to_string(m.id)
               )

      assert id == m.id
      assert_receive {:message_deleted, ^id}
    end

    test "a guest cannot remove somebody else's message" do
      %{build: build} = real_build!()
      m = guest_post(build.id, named_guest!(build.id, "a"))
      other = named_guest!(build.id, "b")

      assert {:reply, {:error, %{"code" => "forbidden"}}, _} =
               ChatModeration.delete_message(socket(build.id, %{guest_id: other}), m.id)
    end

    test "a report of the owner's message skips the desk; of a guest's, lands on it" do
      %{build: build, owner: owner} = real_build!()
      {:ok, host_msg} = BuildMessages.create(build.id, owner.id, "house rules")
      guest_msg = guest_post(build.id, named_guest!(build.id, "s"), "buy my stuff")
      reporter = named_guest!(build.id, "r")
      s = socket(build.id, %{guest_id: reporter})

      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build.id}")

      assert ChatModeration.host_authored?(build, host_msg)
      refute ChatModeration.host_authored?(build, guest_msg)

      assert {:reply, {:ok, _}, _} = ChatModeration.report_message(s, host_msg.id, nil)
      assert {:reply, {:ok, _}, _} = ChatModeration.report_message(s, guest_msg.id, "spam")

      # The hide reaches only this person's sockets.
      host_id = host_msg.id
      assert_receive {:message_hidden, ^host_id, ^reporter}

      assert Enum.map(Moderation.open_for_hosts(build.id), & &1.message_id) == [guest_msg.id]

      [row] = Repo.all(from(x in ContentReport, where: x.message_id == ^host_msg.id))
      assert row.host_status == "platform_only"
      assert row.reporter_token == reporter
    end

    test "a guest with no name is asked for one before reporting" do
      %{build: build} = real_build!()
      m = guest_post(build.id, named_guest!(build.id, "s"))

      assert {:reply, {:error, %{"code" => "name_required"}}, _} =
               ChatModeration.report_message(
                 socket(build.id, %{guest_id: token("nameless")}),
                 m.id,
                 nil
               )
    end

    test "reports are rate-limited through the spam guard" do
      %{build: build} = real_build!()
      m = guest_post(build.id, named_guest!(build.id, "s"))
      s = socket(build.id, %{guest_id: named_guest!(build.id, "r")})

      # `:report` is 10 an hour. The repeats are idempotent in the table, but
      # the guard meters the request, which is what stops a script.
      for _ <- 1..10 do
        assert {:reply, {:ok, _}, _} = ChatModeration.report_message(s, m.id, nil)
      end

      assert {:reply, {:error, %{"code" => "rate_limited"}}, _} =
               ChatModeration.report_message(s, m.id, nil)
    end

    test "only a host resolves a report; Remove deletes and closes it" do
      %{build: build, owner: owner} = real_build!()
      m = guest_post(build.id, named_guest!(build.id, "s"))
      guest = named_guest!(build.id, "r")
      {:ok, _, :new} = Moderation.report_message(build.id, m, {:participant, guest})

      assert {:reply, {:error, %{"code" => "forbidden"}}, _} =
               ChatModeration.resolve_report(socket(build.id, %{guest_id: guest}), m.id, "remove")

      assert {:reply, {:ok, %{"decision" => "removed"}}, _} =
               ChatModeration.resolve_report(
                 socket(build.id, %{user_id: owner.id}),
                 m.id,
                 "remove"
               )

      assert BuildMessages.get_live(build.id, m.id) == nil
      assert Moderation.open_for_hosts(build.id) == []

      assert [{"pending", "removed"}] =
               Repo.all(
                 from(x in ContentReport,
                   where: x.message_id == ^m.id,
                   select: {x.status, x.host_status}
                 )
               )
    end
  end

  # ── direct messages ────────────────────────────────────────────────────────

  # Module level, not inside the describe — ExUnit refuses a def inside one.
  defp dm!(from, to, body) do
    %DirectMessage{}
    |> DirectMessage.changeset(%{"sender_id" => from, "recipient_id" => to, "body" => body})
    |> Repo.insert!()
  end

  describe "direct messages" do
    test "only the sender deletes, and the thread and badge lose it" do
      a = fresh_id()
      b = fresh_id()
      m = dm!(a, b, "oops")
      _ = dm!(a, b, "hi")

      assert Messaging.unread_count(b) == 2
      assert Messaging.delete_own(b, m.id) == {:error, :not_found}
      assert Messaging.delete_own(a, m.id) == {:ok, m.id}

      assert Enum.map(Messaging.list_thread(a, b), & &1["body"]) == ["hi"]
      assert Messaging.unread_count(b) == 1
    end

    test "the recipient reports, it goes to the platform only, and it is hidden for them" do
      a = fresh_id()
      b = fresh_id()
      m = dm!(a, b, "creepy")

      assert Messaging.report(a, m.id, nil) == {:error, :not_found}
      assert Messaging.report(b, m.id, "harassment") == {:ok, m.id}
      assert Messaging.report(b, m.id, "harassment") == {:ok, m.id}

      assert Messaging.list_thread(b, a) == []
      assert Enum.map(Messaging.list_thread(a, b), & &1["body"]) == ["creepy"]

      assert [
               %{
                 kind: "direct_message",
                 host_status: "platform_only",
                 status: "pending",
                 reporter_id: ^b
               }
             ] =
               Repo.all(
                 from(x in ContentReport,
                   where: x.kind == "direct_message" and x.message_id == ^m.id
                 )
               )
    end
  end
end
