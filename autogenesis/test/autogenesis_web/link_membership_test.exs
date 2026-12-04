defmodule AutogenesisWeb.LinkMembershipTest do
  @moduledoc """
  TOOK PART IS NOT A MEMBERSHIP (Sep 17 2026).

  An account's first act on an event (a vote, an RSVP, a chat post) used to
  write the same collaborator row an accepted invitation writes — sometimes
  before the act was even validated — and every member-only door read that row.
  So one junk vote through a forwarded link let a stranger walk back in after
  the host went invite-only, mail invitations in the event's name, read every
  invitee's address, rename the event, pull another member's payment handles
  and open profile cards on everybody who had ever been on it.

  Each test below fails on that code. Sockets are joined through the real
  channels (the join tier table, the share token, the user channel), in :auto
  mode like the other channel suites, because a join fans out across processes.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  import Ecto.Query, only: [from: 2]
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{EventBrief, Identity, Invites, PersonCard, Participants, Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel

  @closed "This event is invite-only now – ask the host to let you in."

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    # Confirmed: EmailConsent (Sep 29 2026) lets Mimi email an invitation to
    # an address nobody on Mimi owns only at the hosts' own proven domain –
    # example.com, like every invitee here.
    owner = user("host") |> Ecto.Changeset.change(confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)) |> Repo.update!()
    %{owner: owner}
  end

  # ── fixtures ────────────────────────────────────────────────────────────────

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "link-#{tag}-#{stamp()}@example.com"})
    u
  end

  defp ast(extra_children \\ [], state \\ %{}) do
    Jason.encode!(%{
      "initial_screen" => "home",
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [%{"type" => "DatePoll", "collection" => "date_votes"} | extra_children]
        }
      },
      "state" => state,
      "actions" => %{}
    })
  end

  # An event anyone with the link can open — the rung every one of these
  # people arrived on.
  defp link_event(owner, raw \\ nil) do
    {:ok, build} =
      Sandbox.create_build(%{prompt: "game night", raw_code: raw || ast(), owner_id: owner.id, title: "Game Night"})

    {:ok, build} = Sandbox.set_visibility(build.id, "link", owner.id)
    build
  end

  defp join_account(user, build, params \\ %{}) do
    AutogenesisWeb.UserSocket
    |> socket("user_socket:#{user.id}", %{user_id: user.id})
    |> subscribe_and_join(BuildChannel, "build:#{build.id}", params)
  end

  defp join_by_link(user, build) do
    {:ok, _, socket} = join_account(user, build, %{"share_token" => build.share_token})
    socket
  end

  defp join_guest(build, token \\ "") do
    {:ok, socket} = connect(AutogenesisWeb.UserSocket, %{"guest" => token})
    subscribe_and_join(socket, "build:#{build.id}", %{"share_token" => build.share_token})
  end

  defp user_channel(user) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{user.id}", %{})

    socket
  end

  # Takes part the way a stranger with the link does: a real vote.
  defp vote(socket, date \\ "2026-11-07") do
    ref = push(socket, "date_poll_vote", %{"collection" => "date_votes", "date" => date})
    assert_reply ref, :ok, _
  end

  defp assert_closed(socket) do
    ref = Process.monitor(socket.channel_pid)
    assert_receive {:DOWN, ^ref, :process, _, _}, 2_000
  end

  # ── 6. promote only after success ───────────────────────────────────────────

  describe "taking part is recorded only after the act lands" do
    test "a junk vote puts nobody on the list; a real one records a link place", %{owner: owner} do
      build = link_event(owner)
      stranger = user("stranger")
      socket = join_by_link(stranger, build)

      ref = push(socket, "date_poll_vote", %{"collection" => "date_votes", "date" => "not-a-date"})
      assert_reply ref, :error, _

      ref = push(socket, "date_poll_vote", %{"collection" => "no_such_poll", "date" => "2026-11-07"})
      assert_reply ref, :error, _

      refute Sandbox.collaborator?(build.id, stranger.id),
             "a refused vote joined the event (promotion ran before validation)"

      vote(socket)

      assert Sandbox.member_source(build.id, stranger.id) == "link"
      refute Sandbox.full_member?(build, stranger.id), "taking part through the link made a member"
    end

    test "a guestbook line into a collection that isn't there joins nobody", %{owner: owner} do
      build = link_event(owner)
      stranger = user("signer")
      socket = join_by_link(stranger, build)

      ref = push(socket, "guestbook_sign", %{"collection" => "nope", "text" => "hi"})
      assert_reply ref, :error, _
      refute Sandbox.collaborator?(build.id, stranger.id)
    end
  end

  # ── 1 + 2. the private switch is a decision ─────────────────────────────────

  # ── taking part counts on the socket that did it ────────────────────────────

  describe "the acting tier" do
    # A connection's tier is fixed at join (it picks the surface), but the write
    # gates read the list live: a signed-in guest who takes part is on it at
    # once, not only after reopening the event (Sep 16 2026).
    test "a signed-in guest who votes gets guest-list buttons and shared fields on the same socket", %{owner: owner} do
      raw =
        Jason.encode!(%{
          "initial_screen" => "home",
          "screens" => %{
            "home" => %{
              "type" => "Page",
              "children" => [
                %{"type" => "DatePoll", "collection" => "date_votes"},
                %{"type" => "Button", "label" => "Cheer", "action_id" => "cheer"},
                %{"type" => "TextInput", "bind" => "$state.note"}
              ]
            }
          },
          "state" => %{"note" => ""},
          "actions" => %{"cheer" => %{"type" => "show_toast", "message" => "Nice one"}}
        })

      build = link_event(owner, raw)
      stranger = user("cheerer")
      socket = join_by_link(stranger, build)

      ref = push(socket, "dispatch_action", %{"action_id" => "cheer", "payload" => nil, "local_state" => %{}})
      assert_reply ref, :error, %{message: "This action isn't available to visitors."}
      ref = push(socket, "update_input", %{"bind" => "$state.note", "value" => "hi"})
      assert_reply ref, :error, %{message: "Shared inputs aren't available to visitors."}

      vote(socket)

      ref = push(socket, "dispatch_action", %{"action_id" => "cheer", "payload" => nil, "local_state" => %{}})
      assert_reply ref, :ok, _, 3000
      ref = push(socket, "update_input", %{"bind" => "$state.note", "value" => "hi"})
      assert_reply ref, :ok, _
    end

    test "a link guest with no account stays a visitor after taking part", %{owner: owner} do
      build = link_event(owner)
      {:ok, _, guest} = join_guest(build)
      ref = push(guest, "set_participant", %{"name" => "Pat"})
      assert_reply ref, :ok, _

      assert BuildChannel.Writes.acting_tier(guest, build) == "external"
    end
  end

  describe "going invite-only" do
    test "a link participant's open page is closed and the door stays shut until the host keeps them",
         %{owner: owner} do
      build = link_event(owner)
      stranger = user("voter")
      socket = join_by_link(stranger, build)
      vote(socket)

      {:ok, _, host} = join_account(owner, build)
      owner_channel = user_channel(owner)

      ref = push(owner_channel, "set_visibility", %{"build_id" => build.id, "visibility" => "private"})
      assert_reply ref, :ok, %{"link_participants" => 1}, 5_000

      # The open page hears the invite-only line and is closed.
      assert_push "removed", %{"message" => @closed}
      assert_closed(socket)

      # Coming back — with the link, or without it — meets the join itself.
      assert {:error, %{reason: "denied", viewer: "authed"}} = join_account(stranger, build, %{"share_token" => build.share_token})
      assert {:error, %{reason: "denied"}} = join_account(stranger, build)

      # The host's question, and the answer.
      ref = push(host, "link_participants", %{"context" => "private_switch"})
      assert_reply ref, :ok, %{"count" => 1, "people" => [%{"key" => key, "kind" => "account"}]}
      assert key == to_string(stranger.id)

      ref = push(host, "resolve_link_participants", %{"keep" => [key]})
      assert_reply ref, :ok, %{"kept" => 1, "removed" => 0, "left" => 0}

      assert Sandbox.member_source(build.id, stranger.id) == "approved"
      assert Sandbox.full_member?(build, stranger.id)
      assert {:ok, _, _} = join_account(stranger, build)
    end

    test "Remove ends the place without a ban", %{owner: owner} do
      build = link_event(owner)
      stranger = user("drifter")
      vote(join_by_link(stranger, build))

      {:ok, private} = Sandbox.set_visibility(build.id, "private", owner.id)
      {:ok, _, host} = join_account(owner, private)

      ref = push(host, "resolve_link_participants", %{"all" => "remove"})
      assert_reply ref, :ok, %{"removed" => 1, "kept" => 0}

      refute Sandbox.collaborator?(build.id, stranger.id)
      refute Autogenesis.EventBans.banned?(build.id, stranger.id)
    end

    test "only a host answers the question", %{owner: owner} do
      build = link_event(owner)
      member = user("invited")
      :ok = Sandbox.add_member(build, member.id, "invite")
      {:ok, _, socket} = join_account(member, build)

      ref = push(socket, "resolve_link_participants", %{"all" => "keep"})
      assert_reply ref, :error, %{"code" => "forbidden"}

      ref = push(socket, "link_participants", %{})
      assert_reply ref, :error, %{"code" => "forbidden"}
    end

    test "an invited member keeps the door through the switch", %{owner: owner} do
      build = link_event(owner)
      member = user("friend")
      :ok = Sandbox.add_member(build, member.id, "invite")
      {:ok, _} = Sandbox.set_visibility(build.id, "private", owner.id)

      assert {:ok, _, _} = join_account(member, Sandbox.get_build!(build.id))
    end

    test "a link guest's mailed rejoin code does not reopen an invite-only event", %{owner: owner} do
      build = link_event(owner)
      {:ok, _, guest} = join_guest(build)
      ref = push(guest, "set_participant", %{"name" => "Pat", "email" => "pat-#{stamp()}@example.com"})
      assert_reply ref, :ok, _

      p = Participants.get(build.id, guest.assigns.guest_id)
      assert p.source == "link"

      {:ok, _} = Sandbox.set_visibility(build.id, "private", owner.id)
      {:ok, fresh} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
      assert {:error, %{reason: "denied"}} = subscribe_and_join(fresh, "build:#{build.id}", %{"invite" => p.claim_code})
    end
  end

  # ── every door that goes invite-only asks the same question ─────────────────

  defp funnel_props(build, event) do
    Repo.all(
      from f in "funnel_events",
        where: f.event == ^event and f.build_id == ^build.id,
        select: f.props
    )
  end

  defp desk_row(build, id) do
    build.id |> EventBrief.desk() |> Map.get("rows") |> Enum.find(&(&1["id"] == id))
  end

  describe "the keep-them question behind the other doors" do
    for door <- ~w(settings ask_mimi) do
      test "going invite-only through #{door} replies with who came by the link", %{owner: owner} do
        build = link_event(owner)
        vote(join_by_link(user("voter"), build))
        {:ok, _, host} = join_account(owner, build)

        ref = push(host, "apply_fact_change", %{"change" => %{"visibility" => "private"}, "door" => unquote(door)})
        assert_reply ref, :ok, %{"link_participants" => 1}, 5_000
        assert Sandbox.get_build!(build.id).visibility == "private"

        # The sheet that reply opens counts the offer under this door.
        ref = push(host, "link_participants", %{"context" => "private_switch", "door" => unquote(door)})
        assert_reply ref, :ok, %{"count" => 1}
        assert [%{"door" => unquote(door), "count" => 1}] = funnel_props(build, "link_review_offered")
      end
    end

    test "any other change through the same door asks nothing", %{owner: owner} do
      build = link_event(owner)
      vote(join_by_link(user("voter"), build))
      {:ok, _, host} = join_account(owner, build)

      ref = push(host, "apply_fact_change", %{"change" => %{"capacity" => 12}, "door" => "ask_mimi"})
      assert_reply ref, :ok, %{"link_participants" => 0}, 5_000
    end

    test "nobody answered: the desk carries it until a host does", %{owner: owner} do
      build = link_event(owner)
      vote(join_by_link(user("voter"), build))
      vote(join_by_link(user("other"), build))

      # Open to the link: there is no question.
      refute desk_row(build, "link_review")

      # Made invite-only by a door that never showed the sheet.
      {:ok, _, host} = join_account(owner, build)
      ref = push(host, "apply_fact_change", %{"change" => %{"visibility" => "private"}, "door" => "ask_mimi"})
      assert_reply ref, :ok, %{"link_participants" => 2}, 5_000

      row = desk_row(build, "link_review")
      assert row["title"] == "2 people came by the link – keep them?"
      assert row["action"] == %{"kind" => "link_review", "count" => 2}
      assert row["urgent"] == true

      # The row opens the same sheet; its answer is counted under desk_row.
      ref = push(host, "link_participants", %{"door" => "desk_row"})
      assert_reply ref, :ok, %{"count" => 2}
      ref = push(host, "resolve_link_participants", %{"all" => "keep", "door" => "desk_row"})
      assert_reply ref, :ok, %{"kept" => 2}

      assert [%{"door" => "desk_row"}] = funnel_props(build, "link_review_offered")
      assert [%{"door" => "desk_row", "decision" => "keep"}] = funnel_props(build, "link_review_resolved")
      refute desk_row(build, "link_review"), "the row outlived the decision"
    end
  end

  # ── the card inside the event ───────────────────────────────────────────────

  describe "a profile card opened inside the event" do
    defp card(socket, subject) do
      ref = push(socket, "person_card", %{"member_key" => to_string(subject.id)})
      assert_reply ref, status, body, 2_000
      {status, body}
    end

    test "two people who came by the link do not open each other's cards", %{owner: owner} do
      build = link_event(owner)
      [a, b] = for t <- ~w(a b), do: user(t)
      sa = join_by_link(a, build)
      vote(sa)
      vote(join_by_link(b, build))

      assert {:error, %{"code" => "forbidden"}} = card(sa, b)
      assert Enum.any?(funnel_props(build, "privileged_refused"), &(&1["call"] == "person_card" and &1["reason"] == "link_only"))

      # An invited member does not reach a link-only person either.
      member = user("member")
      :ok = Sandbox.add_member(build, member.id, "invite")
      {:ok, _, sm} = join_account(member, build)
      assert {:error, %{"code" => "forbidden"}} = card(sm, b)

      # The host sees everyone on their own event.
      {:ok, _, host} = join_account(owner, build)
      assert {:ok, %{"member_key" => key}} = card(host, b)
      assert key == to_string(b.id)
    end

    test "members on an open list still open each other's cards, and the host's", %{owner: owner} do
      build = link_event(owner)
      [a, b] = for t <- ~w(a b), do: user(t)
      for u <- [a, b], do: :ok = Sandbox.add_member(build, u.id, "invite")
      {:ok, _, sa} = join_account(a, build)

      assert {:ok, _} = card(sa, b)
      assert {:ok, _} = card(sa, owner)

      # Kept by the host, a link participant is a member like any other.
      c = user("c")
      vote(join_by_link(c, build))
      assert {:error, _} = card(sa, c)
      :ok = Sandbox.add_member(build, c.id, "approved")
      assert {:ok, _} = card(sa, c)
    end
  end

  # ── 3 + 4. invitations ──────────────────────────────────────────────────────

  describe "invitations are the members' and the list is the hosts'" do
    # Sep 16 2026 (the owner's call): somebody who came by the link and took
    # part MAY invite when the host lets guests invite – within a daily cap –
    # and still never sees who else was asked.
    test "a link participant may invite once they take part, and still sees no invitee", %{owner: owner} do
      build = link_event(owner)
      invitee = user("asked")
      {:ok, _} = Invites.send(build.id, owner.id, invitee.email)
      {:ok, _} = Invites.send(build.id, owner.id, "no-account-#{stamp()}@example.com")

      stranger = user("forwarded")
      socket = join_by_link(stranger, build)
      vote(socket)

      # The vote put them on the list, and this socket is told at once.
      assert_push "may_invite", %{"may_invite" => true}
      assert Invites.may_invite?(build, stranger.id)

      ref = push(socket, "invite", %{"email" => "someone-#{stamp()}@example.com"})
      assert_reply ref, :ok, _

      ref = push(socket, "list_invites", %{})
      assert_reply ref, :ok, %{invites: invites, level: "counts", counts: %{"pending" => 3}}
      assert length(invites) == 3

      for i <- invites do
        refute Map.has_key?(i, :receiver_email), "an invitee's address reached somebody who came by the link"
        refute Map.has_key?(i, :receiver), "an invitee's name reached somebody who came by the link"
        refute Map.has_key?(i, :sender_email)
      end
    end

    test "a link participant's invitations stop at the daily cap; \"hosts only\" stops them outright", %{owner: owner} do
      build = link_event(owner)
      stranger = user("keen")
      socket = join_by_link(stranger, build)
      vote(socket)

      for _ <- 1..Invites.link_guest_daily() do
        assert {:ok, _} = Invites.send(build.id, stranger.id, "cap-#{stamp()}@example.com")
      end

      assert {:error, "That's today's invitations from you" <> _} =
               Invites.send(build.id, stranger.id, "cap-#{stamp()}@example.com")

      # An invited member is not counted.
      member = user("member")
      :ok = Sandbox.add_member(build, member.id, "invite")
      for _ <- 1..(Invites.link_guest_daily() + 1),
          do: assert({:ok, _} = Invites.send(build.id, member.id, "free-#{stamp()}@example.com"))

      {:ok, build} = Sandbox.set_event_details(build.id, %{"invite_policy" => "hosts"})
      refute Invites.may_invite?(build, stranger.id)
    end

    test "a member sees who was asked but never an address; hosts see the addresses", %{owner: owner} do
      build = link_event(owner)
      invitee = user("asked")
      {:ok, _} = Invites.send(build.id, owner.id, invitee.email)

      member = user("member")
      :ok = Sandbox.add_member(build, member.id, "invite")
      {:ok, _, socket} = join_account(member, build)

      ref = push(socket, "list_invites", %{})
      assert_reply ref, :ok, %{invites: [row], level: "names"}
      assert row.receiver_email == nil
      assert row.sender_email == nil
      assert %{} = row.receiver
      assert Invites.may_invite?(build, member.id)

      {:ok, _, host} = join_account(owner, build)
      ref = push(host, "list_invites", %{})
      assert_reply ref, :ok, %{invites: [host_row], level: "hosts"}
      assert host_row.receiver_email == invitee.email
      # The inviter's own address rides nowhere, not even to the hosts.
      assert host_row.sender_email == nil
    end

    test "\"hosts\" means hosts: a member is refused and sees no names", %{owner: owner} do
      build = link_event(owner)
      {:ok, build} = Sandbox.set_event_details(build.id, %{"invite_policy" => "hosts", "guest_list" => "hosts"})
      member = user("member")
      :ok = Sandbox.add_member(build, member.id, "invite")
      {:ok, _} = Invites.send(build.id, owner.id, user("asked").email)

      refute Invites.may_invite?(build, member.id)

      {:ok, _, socket} = join_account(member, build)
      ref = push(socket, "list_invites", %{})
      assert_reply ref, :ok, %{level: "counts"}
    end
  end

  # ── 5. rename ───────────────────────────────────────────────────────────────

  describe "the event's name is the hosts'" do
    test "a member cannot rename it or change its icon; the owner can", %{owner: owner} do
      build = link_event(owner)
      member = user("member")
      :ok = Sandbox.add_member(build, member.id, "invite")
      channel = user_channel(member)

      ref = push(channel, "update_title", %{"build_id" => build.id, "title" => "Mine now"})
      assert_reply ref, :error, _, 5_000
      ref = push(channel, "update_icon", %{"build_id" => build.id, "icon" => "💀"})
      assert_reply ref, :error, _, 5_000

      assert Sandbox.get_build!(build.id).title == "Game Night"
      assert {:error, _} = Autogenesis.Builds.save_title(build.id, "Nope", nil, member.id)

      ref = push(user_channel(owner), "update_title", %{"build_id" => build.id, "title" => "Game Night II"})
      assert_reply ref, :ok, _, 5_000
      assert Sandbox.get_build!(build.id).title == "Game Night II"
    end
  end

  # ── 7. payment handles ──────────────────────────────────────────────────────

  defp with_handles(user, handle) do
    user |> Ecto.Changeset.change(payments: %{"venmo" => handle}) |> Repo.update!()
  end

  defp pay(socket, member) do
    ref = push(socket, "pay_member_intent", %{"member" => to_string(member.id)})
    assert_reply ref, :ok, %{"effects" => [effect]}
    effect
  end

  describe "a payment handle is reached through a debt" do
    test "the payer reaches the person they owe, and not a bystander", %{owner: owner} do
      [ana, bea, cy] = for t <- ~w(ana bea cy), do: user(t)
      bea = with_handles(bea, "bea-pays")
      cy = with_handles(cy, "cy-private")

      settlement = %{
        "type" => "Settlement",
        "members_source" => "$rsvp.going",
        "member_id_field" => "key",
        "expenses_source" => "$state.expenses"
      }

      # Bea paid for Ana and herself. Cy is going and owes nobody anything.
      expenses = [%{"amount" => 30, "paid_by" => to_string(bea.id), "split_among" => [to_string(ana.id), to_string(bea.id)]}]
      build = link_event(owner, ast([settlement], %{"expenses" => expenses}))

      sockets =
        for u <- [ana, bea, cy], into: %{} do
          s = join_by_link(u, build)
          ref = push(s, "rsvp_set", %{"status" => "going"})
          assert_reply ref, :ok, _
          {u.id, s}
        end

      assert %{"available" => true, "handles" => %{"venmo" => "bea-pays"}} = pay(sockets[ana.id], bea)

      assert %{"available" => false, "handles" => handles} = pay(sockets[ana.id], cy)
      assert handles == %{}, "a member pulled the handles of somebody they owe nothing"
    end

    test "without a settle-up, somebody who came by the link reaches no member's handles", %{owner: owner} do
      build = link_event(owner)
      member = user("member") |> with_handles("member-venmo")
      :ok = Sandbox.add_member(build, member.id, "invite")

      stranger = user("stranger")
      socket = join_by_link(stranger, build)
      vote(socket)

      assert %{"available" => false, "handles" => %{}} = pay(socket, member)
    end

    test "two members on an open list still reach each other where there is no settle-up", %{owner: owner} do
      build = link_event(owner)
      member = user("member") |> with_handles("member-venmo")
      other = user("other")
      :ok = Sandbox.add_member(build, member.id, "invite")
      :ok = Sandbox.add_member(build, other.id, "invite")
      {:ok, _, socket} = join_account(other, build)

      assert %{"available" => true} = pay(socket, member)
    end
  end

  # ── 8. profile cards ────────────────────────────────────────────────────────

  describe "having been at an event together" do
    test "a vote through the link is not knowing everybody there", %{owner: owner} do
      build = link_event(owner)
      [a, b] = for t <- ~w(a b), do: user(t)
      for u <- [a, b], do: vote(join_by_link(u, build))

      assert Sandbox.collaborator?(build.id, a.id) and Sandbox.collaborator?(build.id, b.id)
      refute PersonCard.known?(a.id, to_string(b.id)), "co-attendance through the link opened a profile card"
    end

    test "members on a hosts-only guest list did not see each other there", %{owner: owner} do
      build = link_event(owner)
      [a, b] = for t <- ~w(a b), do: user(t)
      for u <- [a, b], do: :ok = Sandbox.add_member(build, u.id, "invite")

      {:ok, _} = Sandbox.set_event_details(build.id, %{"guest_list" => "hosts"})
      refute PersonCard.known?(a.id, to_string(b.id))

      {:ok, _} = Sandbox.set_event_details(build.id, %{"guest_list" => "open"})
      assert PersonCard.known?(a.id, to_string(b.id))

      # The host is never hidden from their own guests.
      assert PersonCard.known?(a.id, to_string(owner.id))
    end
  end

  # ── 9. device sign-in ───────────────────────────────────────────────────────

  describe "signing in carries history, not a door" do
    test "a guest who took part on a link event that went invite-only gets no place", %{owner: owner} do
      build = link_event(owner)
      {:ok, _, guest} = join_guest(build)
      token = guest.assigns.guest_id
      ref = push(guest, "set_participant", %{"name" => "Sam"})
      assert_reply ref, :ok, _

      {:ok, _} = Sandbox.set_visibility(build.id, "private", owner.id)
      account = user("sam")

      assert {:ok, %{builds: 1}} = Identity.absorb(account.id, token)
      refute Sandbox.collaborator?(build.id, account.id), "sign-in walked back through a shut door"
    end

    test "on an event still open to the link the place is recorded as link", %{owner: owner} do
      build = link_event(owner)
      {:ok, _, guest} = join_guest(build)
      token = guest.assigns.guest_id
      ref = push(guest, "set_participant", %{"name" => "Sam"})
      assert_reply ref, :ok, _

      account = user("sam")
      assert {:ok, _} = Identity.absorb(account.id, token)
      assert Sandbox.member_source(build.id, account.id) == "link"
    end
  end
end
