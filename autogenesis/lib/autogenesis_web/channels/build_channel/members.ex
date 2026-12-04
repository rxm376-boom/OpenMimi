defmodule AutogenesisWeb.BuildChannel.Members do
  @moduledoc """
  Taking somebody off an event — "Remove", and "Remove and don't let back in".

  Helpers for the `remove_member` / `unban_member` / `list_members` handlers
  and the `{:access_ended, key}` message, which stay in
  `AutogenesisWeb.BuildChannel` in clause order (CLEANUP-PLAN, section 7).

  ## The two acts

  REMOVE tidies a list. The person comes off the roster, their invite row goes
  so a fresh invite works, and before the event their RSVP goes with them. On
  an event that already happened `Memberships.release/3` keeps the fact that
  they were there, and their RSVP stands as the record of who came.

  BAN is remove plus a door that stays shut (`Autogenesis.EventBans`). The ban
  row is written FIRST, so a re-entry racing the removal already meets it.
  Then, beyond what Remove does: the RSVP is cleared whatever the date (a
  banned person does not hold a seat or a line on the who-came list), pending
  email invitations to their address are deleted, and a join request still
  waiting on the host is settled silently. The attendance tombstone rule is
  untouched — a ban does not delete somebody's memory of a night that
  happened. Their messages and photos stay.

  ## Who may

  A host (`Writes.host?/2`: the owner or a co-host). Never the owner.
  Banning a CO-HOST is the owner's call alone; nobody bans themselves.

  ## Open pages

  Both acts close the person's open sockets on this event at once: a
  `{:access_ended, key}` broadcast on the build topic, which each socket
  compares against its own identity. The matching socket is pushed "removed"
  with `EventBans.refusal/0` and stops. The old comment on remove_member
  admitted a removed person kept a live page until their next join.
  """

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{EventBans, Memberships, Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel.{Components, Writes}

  @doc "The payload of the \"removed\" push. Deliberately the same for both acts."
  def removed_payload, do: %{"message" => EventBans.refusal()}

  @doc """
  Refuse a handler call from somebody who is no longer on the event: tell the
  page, reply with the calm line, and end the channel.
  """
  def refuse(socket) do
    Phoenix.Channel.push(socket, "removed", removed_payload())
    {:stop, :normal, {:error, %{"code" => "removed", "message" => EventBans.refusal()}}, socket}
  end

  @doc """
  The line a page hears when the event it was opened through went
  invite-only (Sep 17 2026). Not the removal line: nobody took them off
  anything, the door changed. The app handles it on the same "removed" push —
  the page closes with this line, and opening it again meets the join's own
  answer (ask to join, for an account).
  """
  def closed_payload, do: %{"message" => "This event is invite-only now – ask the host to let you in."}

  @doc "Close a socket the event no longer admits (see `closed_payload/0`)."
  def close(socket) do
    Phoenix.Channel.push(socket, "removed", closed_payload())
    {:stop, :normal, socket}
  end

  @doc "Refuse a handler call from a socket the event no longer admits."
  def refuse_closed(socket) do
    Phoenix.Channel.push(socket, "removed", closed_payload())
    {:stop, :normal, {:error, Map.put(closed_payload(), "code", "not_admitted")}, socket}
  end

  @link_review_doors ~w(people_sheet settings ask_mimi edit_box desk_row people_row)

  @doc """
  WHICH DOOR brought the host to the keep-them question, for telemetry:
  `people_sheet` (Who can get in), `settings` / `ask_mimi` / `edit_box` (the
  fact-change doors), `desk_row` (the standing "came by the link" row), or
  `people_row` (Keep them on one person in People).
  An older app that only says `"context": "private_switch"` came from the
  People sheet, the one door it had. Anything else is `unknown`.
  """
  def link_review_door(%{"door" => d}) when d in @link_review_doors, do: d
  def link_review_door(%{"context" => "private_switch"}), do: "people_sheet"
  def link_review_door(_), do: "unknown"

  @doc """
  THE KEEP-THEM QUESTION, ANSWERED (Sep 17 2026). The host just made the
  event invite-only, or opened People later, and decides what happens to the
  people who only came by the link:

    * `keep` — their standing becomes "approved"; they are members now.
    * `remove` — the ordinary Remove, one by one (their RSVP goes before the
      event, the fact of having been there stays after it, their open pages
      close). Never a ban: they can ask to join, and the host can say yes.

  `keys` are unified keys and are matched against the CURRENT link list, so a
  stale sheet cannot remove a member who was invited in the meantime. Hosts
  only (`Writes.host?/2`). Replies `%{"kept", "removed", "left"}`.
  """
  def resolve_link(socket, params) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    user_id = socket.assigns[:user_id]

    if Writes.host?(user_id, build) do
      current = Sandbox.link_participants(build.id)
      current_keys = MapSet.new(current, & &1["key"])
      wanted = fn list -> list |> List.wrap() |> Enum.map(&to_string/1) |> Enum.filter(&MapSet.member?(current_keys, &1)) end

      {keep, remove} =
        case params["all"] do
          "keep" -> {MapSet.to_list(current_keys), []}
          "remove" -> {[], MapSet.to_list(current_keys)}
          _ -> {wanted.(params["keep"]), wanted.(params["remove"]) -- wanted.(params["keep"])}
        end

      kept = Sandbox.keep_link_participants(build.id, keep)

      removed =
        Enum.count(remove, fn uid ->
          account =
            case Integer.parse(uid) do
              {id, ""} -> id
              _ -> nil
            end

          match?({:reply, {:ok, _}, _}, do_remove(socket, build, uid, account, false, false))
        end)

      Autogenesis.Funnel.track("link_review_resolved", %{
        user_id: user_id,
        build_id: build.id,
        props: %{
          "decision" => to_string(params["all"] || "review"),
          "offered" => MapSet.size(current_keys),
          "kept" => kept,
          "removed" => removed,
          "visibility" => build.visibility,
          "door" => link_review_door(params),
          "by" => if(user_id == build.owner_id, do: "owner", else: "cohost")
        }
      })

      if kept > 0, do: Components.broadcast_build(build.id, {:collaborator_added, nil})

      {:reply, {:ok, %{"kept" => kept, "removed" => removed, "left" => length(Sandbox.link_participants(build.id))}}, socket}
    else
      Autogenesis.Funnel.track("privileged_refused", %{
        user_id: user_id,
        build_id: build.id,
        props: %{"call" => "resolve_link", "reason" => "not_host"}
      })

      {:reply, {:error, %{"code" => "forbidden", "message" => "Only a host can decide that."}}, socket}
    end
  end

  @doc "Does an `{:access_ended, key}` broadcast name THIS socket's person?"
  def ended_for?(socket, key) when is_binary(key) and key != "" do
    ids =
      [socket.assigns[:user_id], socket.assigns[:guest_id]]
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&to_string/1)

    key in ids
  end

  def ended_for?(_socket, _key), do: false

  @doc """
  The `remove_member` handler body. `ban?` is the client's `"ban": true`;
  `tell?` its `"tell": true` (UX-AUDIT-6 L1).
  """
  def remove(socket, uid, ban?, tell? \\ false) when is_binary(uid) do
    build_id = socket.assigns.build_id
    build = Sandbox.get_build!(build_id)
    caller = socket.assigns[:user_id] || socket.assigns[:guest_id]

    account =
      case Integer.parse(uid) do
        {id, ""} -> id
        _ -> nil
      end

    cond do
      not Writes.host?(caller, build) ->
        {:reply, {:error, %{"code" => "forbidden"}}, socket}

      uid == to_string(build.owner_id) ->
        {:reply, {:error, %{"code" => "invalid", "message" => "The owner can't be removed."}}, socket}

      ban? and uid == to_string(caller) ->
        {:reply, {:error, %{"code" => "invalid", "message" => "You can't do that to yourself."}}, socket}

      # Naming a co-host and taking one away are the same power, and only the
      # owner names them – so a co-host can no longer REMOVE another one either
      # (only ban was refused before). Leaving yourself is `leave_build`.
      is_integer(account) and Sandbox.cohost?(build_id, account) and
          not Writes.owner?(socket.assigns[:user_id], build) ->
        {:reply,
         {:error,
          %{"code" => "forbidden", "message" => "Only the host who made this event can remove a co-host."}},
         socket}

      true ->
        do_remove(socket, build, uid, account, ban?, tell?)
    end
  end

  defp do_remove(socket, build, uid, account, ban?, tell?) do
    build_id = build.id
    banned_by = socket.assigns[:user_id]

    # UX-AUDIT-6 L1 – THE HOST'S CHOICE, NEVER AUTOMATIC (the same ruling as
    # round five's turned-down request). Somebody who said going or maybe is
    # planning their evening round it, so a host may tell them – in words the
    # host can read and change ("joining.removed", "rsvp.email.removed"). Sent
    # FIRST, while their record and address still exist; removing somebody who
    # never answered stays quiet whatever the client asked.
    told? = tell? and not Memberships.happened?(build) and told_removed(build, uid)

    # UX-AUDIT-6 M3: a host taking off somebody who paid still owes them. Kept
    # HERE, before anything goes: for an account, `Memberships.release/3`
    # below clears the answer (the tick with it) before the cleanup further
    # down would ever read it. Only when the answer is about to go.
    if ban? or not Memberships.happened?(build),
      do: Autogenesis.PaidBack.keep(build, uid, "removed")

    {ban_result, result, email} =
      if is_integer(account) do
        ban_result = if ban?, do: EventBans.ban(build_id, account, banned_by: banned_by), else: :skip

        # Drop their invite row too (usually "accepted"): a surviving row
        # keeps presenting them as a member on invite surfaces and blocks
        # a fresh re-invite via unique_invite_per_build.
        Autogenesis.Invites.delete_for_receiver(build_id, account)
        # MEMORIES-PLAN §5: on an event that has already happened this keeps
        # the fact that they were there.
        result = Memberships.release(build, account, "removed")

        email =
          case Autogenesis.Accounts.get_user(account) do
            %{email: e} -> e
            _ -> nil
          end

        {ban_result, result, email}
      else
        participant = Autogenesis.Participants.get(build_id, uid)
        email = participant && participant.email

        ban_result =
          if ban?,
            do: EventBans.ban(build_id, uid, email: email, name: participant && participant.name, banned_by: banned_by),
            else: :skip

        {ban_result, Autogenesis.Participants.remove(build_id, uid), email}
      end

    cond do
      match?({:error, _}, ban_result) ->
        {:reply, {:error, %{"code" => "failed", "message" => "Couldn't do that – try again."}}, socket}

      # A ban stands whether or not there was still a roster row to take away
      # (somebody who only ever looked, or who left a moment ago). A plain
      # remove of nobody is what it always was.
      not ban? and not match?({:ok, _}, result) ->
        {:reply, {:error, %{"code" => "not_found", "message" => "Member not found."}}, socket}

      true ->
        # A removed member's RSVP goes with them while the seat is still real;
        # once the event has happened a plain remove leaves the record of who
        # came alone (see Memberships). A ban clears it either way.
        if ban? or not Memberships.happened?(build) do
          # (The Paid tick was kept at the top of `do_remove/6`.)
          # UX-AUDIT-6 M1: their plus-ones' records go with the answer.
          Autogenesis.Companions.drop(build, uid)
          Autogenesis.Rsvps.clear_member(build_id, uid)
        end

        # UX-AUDIT-3 M6: a link guest's standing "every week" goes with them
        # (an account's goes in `Memberships.release/3`).
        Autogenesis.StandingRsvps.forget(build_id, uid)

        # UX-AUDIT-5 M1: and what a link guest was bringing is open again
        # (an account's is freed in `Memberships.release/3`). Before the
        # event only – `ClaimRelease.free/3` checks.
        if not is_integer(account), do: Autogenesis.ClaimRelease.free(build, uid, "removed")

        if ban? do
          drop_pending_invitations(build_id, email)
          if is_integer(account), do: EventBans.drop_join_requests(build_id, account)
        end

        Components.broadcast_rsvp_changed(build_id)
        Components.mirror_headcount(socket, build)
        end_access(build, uid, account)

        Autogenesis.Funnel.track("member_removed", %{
          user_id: banned_by,
          build_id: build_id,
          props: %{
            "banned" => ban?,
            "subject" => if(is_integer(account), do: "account", else: "guest"),
            "by" => if(banned_by == build.owner_id, do: "owner", else: "host"),
            "past" => Memberships.happened?(build),
            "told" => told?,
            "had_email" => is_binary(email) and email != ""
          }
        })

        {:reply, {:ok, %{"user_id" => uid, "banned" => ban?}}, socket}
    end
  end

  # Tell somebody who had said going or maybe that they are off the list:
  # email (a guest with no account, or an account without the app) and push
  # (an account). True when they had an answer to be told about.
  defp told_removed(build, key) do
    case Autogenesis.Rsvps.get(build.id, key) do
      %{status: status} when status in ["going", "maybe"] ->
        Autogenesis.GuestConfirm.deliver(build, key, "removed")

        case Integer.parse(key) do
          {uid, ""} ->
            Autogenesis.HostNotify.user(
              uid,
              build,
              Autogenesis.Words.text(build, "joining.removed", %{"title" => build.title || "the event"}),
              %{"kind" => "member_removed"}
            )

          _ ->
            :ok
        end

        true

      _ ->
        false
    end
  rescue
    _ -> false
  end

  @doc """
  UX-AUDIT-5 L1 — "TAKE ME OFF THIS EVENT", a link guest's own Leave.

  An account has had Leave this event for a long time (`leave_build`); a
  guest with no account could say Can't and unsubscribe, and their name and
  email stayed on the host's list for good. This is the same act for them,
  on THEIR OWN token only – the socket's `guest_id`, never a key from the
  client – so nobody can take somebody else off.

  It does what the host's Remove does for a link guest, and nothing it does
  not: the guest record goes (name, email, the invitation it came from);
  before the event their answer goes too, as their seat is real; the standing
  "every week" goes; what they were bringing is freed (`ClaimRelease`, worded
  as a leave – the desk never says who). After the event the answer stays as
  the record of who came, exactly as for an account (`Memberships`).

  THE HOST IS NOT TOLD (owner, Sep 19 2026: leaving is private). No push, no
  email, no desk row naming them; the lists simply repaint without them.
  The page stays open to them as a plain visitor – the app shows "You're
  off this event" – so this socket is not closed.
  """
  def leave_as_guest(socket, tell_paid? \\ false) do
    token = socket.assigns[:guest_id]
    build = Sandbox.get_build!(socket.assigns.build_id)

    participant =
      if is_nil(socket.assigns[:user_id]) and is_binary(token) and token != "",
        do: Autogenesis.Participants.get(build.id, token)

    case participant do
      nil ->
        message =
          if socket.assigns[:user_id],
            do: "Use Leave this event from your events.",
            else: "You're not on this event."

        {:reply, {:error, %{"code" => "not_on_event", "message" => message}}, socket}

      p ->
        answered? = Autogenesis.Rsvps.get(build.id, token) != nil
        standing? = Autogenesis.StandingRsvps.on?(build.id, token)

        # UX-AUDIT-6 M3: only when they chose to tell the host they paid.
        if tell_paid? and not Memberships.happened?(build), do: Autogenesis.PaidBack.keep(build, token, "left")

        case Autogenesis.Participants.remove(build.id, token) do
          {:ok, _} ->
            past? = Memberships.happened?(build)
            unless past? do
              Autogenesis.Companions.drop(build, token)
              Autogenesis.Rsvps.clear_member(build.id, token)
            end
            Autogenesis.StandingRsvps.forget(build.id, token)
            {:ok, freed} = Autogenesis.ClaimRelease.free(build, token, "left")

            Components.broadcast_rsvp_changed(build.id)
            Components.mirror_headcount(socket, build)

            Autogenesis.Funnel.track("guest_left_event", %{
              build_id: build.id,
              props: %{
                "answered" => answered?,
                "had_email" => is_binary(p.email) and p.email != "",
                "freed" => length(freed),
                "standing" => standing?,
                "past" => past?
              }
            })

            {:reply, {:ok, %{"left" => true}}, socket}

          _ ->
            {:reply, {:error, %{"code" => "failed", "message" => "Couldn't do that – try again."}}, socket}
        end
    end
  end

  # An email invitation not yet opened is a `pending:` participant carrying a
  # claim code — a door with the banned person's name on it.
  defp drop_pending_invitations(build_id, email) when is_binary(email) and email != "" do
    e = email |> String.trim() |> String.downcase()

    from(p in Autogenesis.Sandbox.Participant,
      where: p.build_id == ^build_id and p.email == ^e and like(p.token, "pending:%")
    )
    |> Repo.delete_all()

    :ok
  rescue
    _ -> :ok
  end

  defp drop_pending_invitations(_build_id, _email), do: :ok

  # Close their open pages on this event, and take it off an account's home
  # rail without a refresh.
  defp end_access(build, uid, account) do
    # Through the choke point, like every build broadcast (EventPushTest).
    Components.broadcast_build(build.id, {:access_ended, uid})

    if is_integer(account) do
      Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_builds_#{account}", {:rail_changed, build})
    end

    :ok
  end

  @doc "The `unban_member` handler body: let somebody back in."
  def unban(socket, ban_id) do
    build = Sandbox.get_build!(socket.assigns.build_id)
    caller = socket.assigns[:user_id] || socket.assigns[:guest_id]

    cond do
      not Writes.host?(caller, build) ->
        {:reply, {:error, %{"code" => "forbidden"}}, socket}

      true ->
        case EventBans.unban(build.id, ban_id) do
          {:ok, _} ->
            Autogenesis.Funnel.track("member_unbanned", %{
              user_id: socket.assigns[:user_id],
              build_id: build.id,
              props: %{"by" => if(socket.assigns[:user_id] == build.owner_id, do: "owner", else: "host")}
            })

            {:reply, {:ok, %{"ban_id" => to_string(ban_id)}}, socket}

          _ ->
            {:reply, {:error, %{"code" => "not_found", "message" => "They're already allowed back."}}, socket}
        end
    end
  end

  @doc """
  The "Not allowed back" list for `list_members`: hosts only, `[]` for
  everybody else — a guest has no business knowing who a host shut out.
  """
  def banned_for(build, socket) do
    caller = socket.assigns[:user_id] || socket.assigns[:guest_id]

    if Writes.host?(caller, build), do: EventBans.list(build.id), else: []
  rescue
    _ -> []
  end

  @doc """
  Should this socket see a live chat message? False when the sender is an
  account blocked either way against the viewer (`Social.blocked_between?/2`).
  """
  def show_message?(socket, payload) when is_map(payload) do
    sender = Map.get(payload, :user_id) || Map.get(payload, "user_id")
    not Autogenesis.Social.blocked_between?(socket.assigns[:user_id], sender)
  end

  def show_message?(_socket, _payload), do: true

  @doc """
  UX-AUDIT-2 M3: a live chat message as THIS socket may read it – the
  sender's name only when the guest-list gate admits the viewer
  (`GuestPrivacy.gate_message/4`). Returns `{payload, socket}`: the event row
  and host set are kept on the socket for a minute, so a lively chat is not a
  database read per message per open page.
  """
  def gate_live_message(socket, payload) do
    {build, hosts, socket} = chat_gate(socket)
    viewer = socket.assigns[:user_id] || socket.assigns[:guest_id]

    msg = if build, do: Autogenesis.GuestPrivacy.gate_message(payload, build, viewer, hosts), else: payload
    {msg, socket}
  end

  @chat_gate_ttl_ms 60_000

  defp chat_gate(socket) do
    now = System.monotonic_time(:millisecond)

    case socket.assigns[:chat_gate] do
      {at, build, hosts} when now - at < @chat_gate_ttl_ms ->
        {build, hosts, socket}

      _ ->
        build = Autogenesis.Sandbox.get_build(socket.assigns[:build_id])
        hosts = Autogenesis.GuestPrivacy.host_key_set(build)
        {build, hosts, Phoenix.Socket.assign(socket, :chat_gate, {now, build, hosts})}
    end
  end
end
