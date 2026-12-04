defmodule AutogenesisWeb.BuildChannel.Components do
  @moduledoc """
  Helpers behind the platform halves of page components: undo, guestbook, reviews, Q&A, the leave-behind home, date poll, slot and poll lock, the host's WHEN edit, and the RSVP.

  Split out of `AutogenesisWeb.BuildChannel` (CLEANUP-PLAN, section 7). Every
  `handle_in/3` and `handle_info/2` clause stays in the channel, in its original
  order; these are the private helpers they call.
  """

  require Logger
  alias Autogenesis.Sandbox

  # ── THE CHOKE POINT (RUNNING-PLAN §2) ────────────────────────────────────
  #
  # Every write that changes something about an event already broadcast to
  # "build_<id>" — but each did it itself, at thirty-five call sites, so there
  # was nowhere to hang "and tell this event's own alerts". That missing choke
  # point is the whole reason the `event` topic was left on a fifteen-minute
  # poll: not that push was hard, but that there was no one place to push from.
  #
  # This is that place. Broadcast exactly as before, and when the message
  # carries a PLATFORM FACT, signal the alerts pipeline (debounced — see
  # `Autogenesis.Workers.EventRules`).
  #
  # The tag list is deliberately short. A draft edit, a desk note and a chat
  # message are not facts about the event, and waking every host alert on a
  # keystroke would be a worse bug than the latency this fixes.
  @fact_bearing ~w(rsvp_changed details_changed lifecycle_changed app_state_changed ast_swapped)a

  # Deduped-dispatch reply: the action already ran (this is a retry), so hand back
  # the caller's CURRENT projected state without re-executing. The StateServer
  # update with an identity fn is a no-op read serialized through the writer.
  def reply_current_state(socket, build_id) do
    {:ok, current} =
      Autogenesis.Builds.StateServer.update_on(build_id, AutogenesisWeb.BuildChannel.Writes.socket_surface(socket), fn s -> {s, s} end)

    {:reply,
     {:ok,
      %{
        state: AutogenesisWeb.BuildChannel.Writes.project_for_socket(current, socket),
        local_updates: %{},
        effects: [],
        deduped: true
      }}, socket}
  rescue
    _ -> {:reply, {:ok, %{deduped: true}}, socket}
  end

  # The event as the switch would leave it — what `votes_at_stake/2` is asked
  # about BEFORE anything is written.
  def group_picks_next(build, params) do
    day =
      case params["day"] do
        true ->
          if build.lifecycle == "tbd" do
            {:ok, %{}}
          else
            target = if build.lifecycle == "recurring", do: "recurring", else: nil
            {:ok, %{lifecycle: "tbd", lifecycle_param: target}}
          end

        false ->
          cond do
            build.lifecycle != "tbd" ->
              {:ok, %{}}

            is_binary(params["date"]) and AutogenesisWeb.BuildChannel.Writes.valid_iso_date?(String.slice(params["date"], 0, 10)) ->
              {:ok, %{lifecycle: "dated", lifecycle_param: String.slice(params["date"], 0, 10)}}

            is_binary(params["cadence"]) and Autogenesis.Cadence.valid?(params["cadence"]) ->
              {:ok, %{lifecycle: "recurring", lifecycle_param: params["cadence"]}}

            true ->
              {:error, "Pick the day first."}
          end

        _ ->
          {:ok, %{}}
      end

    # ROUND-DAY-PLAN: who picks a day that is still open – "guests" vote, or
    # the "host" announces it. Rides with the switch above or on its own.
    day =
      with {:ok, next} <- day do
        case params["day_by"] do
          v when v in ["guests", "host"] -> {:ok, Map.put(next, :day_by, v)}
          _ -> {:ok, next}
        end
      end

    with {:ok, next} <- day do
      case params["place"] do
        v when is_boolean(v) ->
          next = Map.put(next, :place_vote, v)
          {:ok, if(v, do: Map.put(next, :location, nil), else: next)}

        _ ->
          {:ok, next}
      end
    end
  end

  # Before the organizer's day (the owner_tz Store key the sweeper uses).
  def past_date?(iso, socket) do
    case Date.from_iso8601(iso) do
      {:ok, d} -> Date.compare(d, owner_today(Sandbox.get_build!(socket.assigns.build_id))) == :lt
      _ -> true
    end
  end

  # A year either way is more than any real move and stops a malformed client
  # walking a schedule off the calendar.
  def plan_days(n) when is_integer(n) and n >= -366 and n <= 366 and n != 0, do: n

  def plan_days(n) when is_binary(n) do
    case Integer.parse(String.trim(n)) do
      {i, ""} -> plan_days(i)
      _ -> 0
    end
  end

  def plan_days(_), do: 0

  # "Sam wants in" → the hosts' devices; the desk row carries the Approve.
  # SETTINGS-PLAN §5: under the chip-in gate the host's job is to look for
  # the money, so that is what it says.
  def notify_hosts_of_request(build, member_key, opts \\ []) do
    name = member_display_name(build, member_key)

    line =
      if opts[:chip_in] == true do
        price = Autogenesis.PaidBack.price(build)
        "#{name} is coming to #{build.title} – let them in once their #{price || "chip-in"} arrives"
      else
        "#{name} wants to join #{build.title}"
      end

    Autogenesis.HostNotify.hosts(build, line, %{
      "kind" => "rsvp_request",
      "open" => "desk",
      "member_key" => member_key,
      # PERSON-MUTE: a host who muted them still has the desk row, silently.
      "_from" => account_of(member_key)
    })
  rescue
    _ -> :ok
  end

  # UX-AUDIT-5 L4: somebody the host already let in asks to bring more.
  def notify_hosts_of_more(build, member_key, extra) do
    name = member_display_name(build, member_key)
    more = if extra == 1, do: "1 more", else: "#{extra} more"

    Autogenesis.HostNotify.hosts(build, "#{name} wants to bring #{more} to #{build.title}", %{
      "kind" => "rsvp_request",
      "open" => "desk",
      "member_key" => member_key,
      "_from" => account_of(member_key)
    })
  rescue
    _ -> :ok
  end

  defp account_of(key) do
    case Integer.parse(to_string(key)) do
      {id, ""} -> id
      _ -> nil
    end
  end

  # A host let someone in off the waitlist: an account gets the in-app +
  # push; a participant gets the email they left for exactly this (the
  # owner-context notify_contact path, rejoin link included).
  #
  # ONE SENTENCE WITH MIMI'S OWN ADMISSION (Sep 17 2026): the host's tap and
  # Mimi's `admit_next` said it two different ways, and only Mimi's was in the
  # words table. Both read "waitlist.admitted" now, so the host edits it once.
  def notify_let_in(build, member_key) do
    # UX-AUDIT-2 L3: the when and the where, and – for a guest with an email –
    # the same confirmation Mimi's admission sends: the event's button with
    # their code, the calendar file and Reply-To (`GuestConfirm` "admitted").
    line = Autogenesis.Words.text(build, "waitlist.admitted", Autogenesis.GuestConfirm.fact_vars(build))

    case Integer.parse(member_key) do
      {uid, ""} ->
        Autogenesis.HostNotify.user(uid, build, line, %{"kind" => "waitlist_let_in"})

      _ ->
        Autogenesis.GuestConfirm.send(build, member_key, "admitted", text: line)
    end
  rescue
    _ -> :ok
  end

  # A full event just freed a seat and people are waiting: the hosts get
  # one nudge that opens the desk (its capacity row says "Let them in").
  #
  # DAYS-AND-SLOTS-PLAN §A2: "a spot" is also a seat on a day with its own
  # limit – the nudge goes when somebody in line can actually be let in now
  # (`DayCapacity.admissible/3`), whichever limit was full.
  def spot_opened(build, ast, was_full?) do
    if was_full? do
      coll = Autogenesis.Rsvps.waitlist_collection(ast)
      rows = if coll, do: Autogenesis.Rsvps.waitlist_rows(build.id, coll), else: []

      if rows != [] and Autogenesis.DayCapacity.admissible(build, ast, rows) != nil do
        Autogenesis.HostNotify.hosts(
          build,
          "A spot opened up at #{build.title} – #{length(rows)} waiting. Let the next person in?",
          %{"kind" => "spot_opened", "open" => "desk"}
        )
      end
    end

    :ok
  rescue
    _ -> :ok
  end

  # "You're in" → the guest, if they hold an account (a token guest sees it
  # on their next open; the payload repaints live sockets either way).
  def notify_guest_approved(build, member_key) do
    # UX-AUDIT M1: a guest with no account heard nothing when the host let
    # them in – the push below needs an account. They get the email, with the
    # calendar file, in the host's words ("rsvp.email.approved").
    Autogenesis.GuestConfirm.send(build, member_key, "approved")

    case Integer.parse(member_key) do
      {uid, ""} ->
        # In the host's words since Sep 17 2026 ("joining.approved").
        Autogenesis.HostNotify.user(
          uid,
          build,
          Autogenesis.Words.text(build, "joining.approved", %{"title" => build.title || "the event"}),
          %{"kind" => "rsvp_approved"}
        )

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  # UX-AUDIT-5 M6: the host turned a request down and chose to say so – the
  # same two legs as notify_guest_approved: the email (a guest without an
  # account, or an account without the app), the push for an account.
  def notify_turned_down(build, member_key) do
    Autogenesis.GuestConfirm.send(build, member_key, "turned_down")

    case Integer.parse(member_key) do
      {uid, ""} ->
        Autogenesis.HostNotify.user(
          uid,
          build,
          Autogenesis.Words.text(build, "joining.turned_down", %{"title" => build.title || "the event"}),
          %{"kind" => "rsvp_turned_down"}
        )

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  # A HOST SET SOMETHING THIS GUEST SEES (owner, Sep 30 2026): their race
  # number, their table, their cabin. They are told – the same two legs as
  # "You're in": the push for an account with the app, the email (the email
  # rule applies) for everyone else – in the host's words ("asks.set"). Only
  # a value that is new or changed, only a question the guest sees; a private
  # one ("paid") is never announced to the person it is about.
  def notify_host_set(build, member_key, before, after_answers, questions) do
    changed =
      for q <- Autogenesis.Asks.shown_to_guest(questions),
          v = Map.get(after_answers || %{}, q["key"]),
          not is_nil(v),
          Map.get(before || %{}, q["key"]) != v,
          do: {q, v}

    if changed != [] do
      title = build.title || "the event"

      text =
        Enum.map_join(changed, " ", fn {q, v} ->
          Autogenesis.Words.text(build, "asks.set", %{
            "title" => title,
            "question" => q["label"],
            "answer" => Autogenesis.Asks.display(v, q)
          })
        end)

      case Integer.parse(to_string(member_key)) do
        {uid, ""} ->
          if Autogenesis.Notifications.has_app?(uid),
            do: Autogenesis.HostNotify.user(uid, build, text, %{"kind" => "asks_set"}),
            else: Autogenesis.GuestConfirm.send(build, to_string(member_key), "assigned", text: text)

        _ ->
          Autogenesis.GuestConfirm.send(build, to_string(member_key), "assigned", text: text)
      end
    end

    :ok
  rescue
    _ -> :ok
  end

  # A QUESTION ANSWERED reaches the person who asked it (WALK-LOG Journey 37,
  # Found broken 8: Marta asked the host something and heard nothing when it
  # was answered). The two legs of a host-set answer: the push for an
  # account with the app, else the email (the email rule applies). In the
  # host's words ("qa.answered"), with the host's own answer in them – words
  # the host wrote, so a guest still only ever gets host-approved words.
  def notify_answered(build, %{} = row) do
    asker = to_string(Map.get(row, "created_by") || "")
    answer = String.trim(to_string(Map.get(row, "answer") || ""))

    if asker != "" and answer != "" and asker not in Autogenesis.Rsvps.host_keys(build) do
      text =
        Autogenesis.Words.text(build, "qa.answered", %{
          "title" => build.title || "the event",
          "question" => String.slice(String.trim(to_string(Map.get(row, "question") || "")), 0, 140),
          "answer" => String.slice(answer, 0, 300)
        })

      case Integer.parse(asker) do
        {uid, ""} ->
          if Autogenesis.Notifications.has_app?(uid),
            do: Autogenesis.HostNotify.user(uid, build, text, %{"kind" => "qa_answered"}),
            else: Autogenesis.GuestConfirm.send(build, asker, "answered", text: text)

        _ ->
          Autogenesis.GuestConfirm.send(build, asker, "answered", text: text)
      end

      Autogenesis.Funnel.track("question_answer_sent", %{build_id: build.id, props: %{}})
    end

    :ok
  rescue
    _ -> :ok
  end

  # UX-AUDIT-5 L4: the host's answer to somebody already let in who asked to
  # bring more. "approve" gives the extra seats when they fit; "decline"
  # keeps the party the host let in. They stay let in either way.
  def decide_more(socket, build, row, decision, user_id) do
    extra = max(row.plus_ones_asked - (row.plus_ones || 0), 0)

    attrs =
      if decision == "approve",
        do: %{"plus_ones" => row.plus_ones_asked, "plus_ones_asked" => nil},
        else: %{"plus_ones_asked" => nil}

    save = fn -> Autogenesis.Rsvps.set(build.id, row.member_key, attrs, to_string(user_id)) end

    # THE LAST SEAT: the extra seats are room and write as one step
    # (`Rsvps.seat_locked/2`).
    saved =
      if decision == "decline" or row.status != "going" do
        save.()
      else
        Autogenesis.Rsvps.seat_locked(build.id, fn ->
          if Autogenesis.Rsvps.full?(build, Autogenesis.Rsvps.counts(build.id), extra, 0), do: {:error, :full}, else: save.()
        end)
      end

    with {:ok, _} <- saved do
      broadcast_rsvp_changed(build.id)
      notify_rail(build, row.member_key)
      mirror_headcount(socket, build)

      Autogenesis.Funnel.track("rsvp_party_growth_decided", %{
        user_id: user_id,
        build_id: build.id,
        props: %{"decision" => decision, "extra" => extra}
      })

      {:reply, {:ok, %{"rsvp" => rsvp_payload(build, socket_identity(socket))}}, socket}
    else
      {:error, :full} -> {:reply, {:error, %{code: "full", message: "No room for #{extra} more – raise the capacity first."}}, socket}
      _ -> {:reply, {:error, %{message: "Couldn't save that – try again."}}, socket}
    end
  end

  def member_display_name(build, member_key) do
    build
    |> AutogenesisWeb.BuildChannel.Access.roster_members()
    |> Enum.find_value("Someone", fn m -> if to_string(m["user_id"]) == member_key, do: m["signature_name"] end) || "Someone"
  rescue
    _ -> "Someone"
  end

  def presence(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: String.trim(v))
  def presence(v) when is_integer(v), do: to_string(v)
  def presence(_), do: nil

  # QUOTA shape: the fills live in a second list keyed back to the row, so an
  # assignment is one more fill and an un-assignment is removing one by id.
  def claim_assign_action(%{via: %{} = via}, ast, build_id, _state, item, member_key, name, claim_id) do
    storage = Autogenesis.Claims.storage(ast, via.source)

    if member_key do
      row =
        %{
          via.key => item,
          via.who => name,
          # The seat is stamped with WHO it is for, so a later "remove" and the
          # guest's own view can both find it without matching on a name.
          "member_key" => member_key,
          "id" => Ecto.UUID.generate()
        }
        # A seat for everyone they bring, when the fills carry a count
        # (WALKS-37-40-PLAN §2) – the same number their own tap would stamp.
        |> then(fn r ->
          case Map.get(via, :qty) do
            q when is_binary(q) -> Map.put(r, q, Autogenesis.Rsvps.party_of(build_id, member_key))
            _ -> r
          end
        end)

      case storage do
        :collection -> %{"type" => "collection_insert", "collection" => via.source, "value_source" => row}
        :state -> %{"type" => "array_push", "target" => via.source, "value_source" => row}
      end
    else
      case storage do
        :collection ->
          %{"type" => "collection_delete", "collection" => via.source, "match_key" => "id", "match_value" => claim_id}

        :state ->
          %{"type" => "array_remove", "target" => via.source, "match_key" => "id", "match_value" => claim_id}
      end
    end
  end

  # ONE-PER-ROW shape: the row itself carries who has it, so assigning is
  # setting that field and clearing is blanking it.
  def claim_assign_action(%{holder: holder} = spec, ast, _build_id, _state, item, _member_key, name, _claim_id)
       when is_binary(holder) do
    value = name || ""

    case Autogenesis.Claims.storage(ast, spec.source) do
      :collection ->
        %{
          "type" => "collection_set_field",
          "collection" => spec.source,
          "match_key" => "id",
          "match_value" => item,
          "field" => holder,
          "value" => value
        }

      :state ->
        %{
          "type" => "array_set_field",
          "target" => spec.source,
          "match_key" => "id",
          "match_value" => item,
          "field" => holder,
          "value" => value
        }
    end
  end

  def claim_assign_action(_spec, _ast, _build_id, _state, _item, _member_key, _name, _claim_id),
    do: %{"type" => "noop"}

  # ROUNDS-PLAN (sessions): one answer per person per SESSION — attendance
  # for one run, one rehearsal, one class. Deliberately lighter than the
  # event's answer: no capacity, deadline, approval, needs or waitlist (those
  # are the organizer's declarations about the EVENT), just the answer, the
  # plus-ones and a note. Session rows never enter the rail pill, the pulse
  # headline or the chase.
  def write_item_rsvp(socket, build, member_key, item, params, set_by) do
    status = params["status"]

    plus =
      case params["plus_ones"] do
        n when is_integer(n) and n >= 0 -> n
        s when is_binary(s) -> (case Integer.parse(String.trim(s)) do
                                  {n, _} when n >= 0 -> n
                                  _ -> 0
                                end)
        _ -> 0
      end
      |> min(Autogenesis.Sandbox.Rsvp.plus_ones_hard_cap())

    # F77: only a Going or a Maybe is held to the session's day.
    why = if status in ["going", "maybe"], do: item_closed(build, item)

    cond do
      status == "clear" ->
        Autogenesis.Rsvps.clear(build.id, member_key, item)
        broadcast_rsvp_changed(build.id)
        {:reply, {:ok, %{"rsvp" => rsvp_payload(build, socket_identity(socket))}}, socket}

      status not in Autogenesis.Sandbox.Rsvp.statuses() ->
        {:reply, {:error, %{code: "invalid", message: "Answer going, maybe or no."}}, socket}

      # F77 (Journey 63): a session's answer obeys the session's day. A run
      # club called off Oct 31 and the run on it still took "I'm in". A No
      # (or clearing) is always fine – only a Going or a Maybe is a promise.
      is_binary(why) ->
        Autogenesis.Funnel.track("item_rsvp_refused", %{build_id: build.id, props: %{"why" => why}})
        {:reply, {:error, %{code: "closed", message: item_closed_words(why)}}, socket}

      true ->
        attrs = %{"status" => status, "plus_ones" => plus, "note" => params["note"], "item" => item}

        case Autogenesis.Rsvps.set(build.id, member_key, attrs, set_by) do
          {:ok, _row} ->
            broadcast_rsvp_changed(build.id)
            {:reply, {:ok, %{"rsvp" => rsvp_payload(build, socket_identity(socket))}}, socket}

          {:error, _} ->
            {:reply, {:error, %{code: "save_failed", message: "Couldn't save your answer – try again."}}, socket}
        end
    end
  end

  @doc """
  Why one session can't take a Going now – `"cancelled" | "off" | "past" |
  "gone"` – or nil. The session's day comes from the page's declared
  schedule (the `agenda` pointer the Rsvp's "for" is paired with): its row
  is found by id among the page's lists, its time read the schedule's way.
  A page with no schedule is judged on the event alone; a day the platform
  cannot read is let through, since there is nothing to judge it by.
  """
  def item_closed(build, item) do
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build) || %{}
    Autogenesis.Rsvps.session_closed(build, ast, item)
  end

  defp item_closed_words("cancelled"), do: "This event is called off."
  defp item_closed_words("off"), do: "That one is called off."
  defp item_closed_words("past"), do: "That one has already happened."
  defp item_closed_words(_), do: "That one isn't on the schedule any more."

  def set_rsvp_closed(socket, closed?) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      case Autogenesis.Rsvps.set_closed(build.id, closed?) do
        {:ok, updated} ->
          broadcast_build(build.id, {:details_changed, updated})
          {:reply, {:ok, %{"rsvp_closed" => closed?}}, socket}

        {:error, _} ->
          {:reply, {:error, %{message: "Couldn't update RSVPs – try again."}}, socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can open or close RSVPs."}}, socket}
    end
  end

  # THE PAGE'S half of an RSVP answer. `write_rsvp/6` did the work and said
  # what happened; this is what the build channel owes the surface that asked.
  #
  # A CLEARED answer now gets the re-gated detail too, where it used to get
  # only the roster. That is the fix rather than a side effect: at the `rsvp`
  # rung the address opens when you answer, so withdrawing an answer closes it
  # again — and the page that was showing the street had no way to learn that.
  def reply_rsvp(socket, build, member_key, {:ok, %{status: status} = result}) do
    # UX-AUDIT M1: an answer WAITING on the host is not a seat. It used to get
    # the calendar link like any "going", and the client said "You're in! ·
    # Add to calendar" to somebody the host had not let in yet.
    approval = Map.get(result, :approval)
    admitted? = approval in [nil, "approved"]

    reply = %{
      "rsvp" => rsvp_payload(build, socket_identity(socket)),
      # Their own detail, re-gated: "address after you RSVP" opens now.
      "build" => AutogenesisWeb.BuildChannel.Writes.gated_detail(build, socket),
      # The first "going" is the moment to offer the calendar (GAP-PLAN E2's
      # affordance, at the right instant).
      "ics_url" => if(status == "going" and admitted?, do: Autogenesis.GuestPrivacy.ics_url_for(build, member_key)),
      "approval" => approval
    }

    {:reply, {:ok, reply}, socket}
  end

  def reply_rsvp(socket, _build, _member_key, {:error, err}), do: {:reply, {:error, err}, socket}

  @doc """
  A GOING IS A GOING (owner, Oct 2 2026): a link guest's going or maybe is
  written with or without an email, and the reply carries `ask_email` so the
  app asks once – optionally – for the address the reminders ride. Accounts
  always have one; a "no" never needs one.
  """
  def ask_email({:reply, {:ok, reply}, socket}, %Autogenesis.Sandbox.Participant{} = p, status)
      when status in ["going", "maybe"] do
    if participant_reachable?(p) do
      {:reply, {:ok, reply}, socket}
    else
      Autogenesis.Funnel.track("rsvp_without_email", %{build_id: socket.assigns.build_id, props: %{"status" => status}})
      {:reply, {:ok, Map.put(reply, "ask_email", true)}, socket}
    end
  end

  def ask_email(reply, _participant, _status), do: reply

  @doc """
  UX-AUDIT-3 M6: the guest's own "every week", riding their answer. Only
  touched when the client sent `every` (an older client, or a host answering
  FOR somebody, never changes it). A standing yes is a yes: `every: true`
  holds only with "going", and any other answer with `every: true` leaves it
  as it was – "can't this week" is this week's answer, not a resignation.
  """
  def apply_every(build, member_key, params, {:ok, _} = result) do
    case {params["every"], params["status"]} do
      {true, "going"} -> Autogenesis.StandingRsvps.set(build, member_key, true)
      {false, _} -> Autogenesis.StandingRsvps.set(build, member_key, false)
      _ -> :ok
    end

    result
  end

  def apply_every(_build, _member_key, _params, result), do: result

  def socket_identity(socket), do: socket.assigns[:user_id] || socket.assigns[:guest_id]

  def rsvp_payload(build, identity) do
    Autogenesis.Rsvps.payload(build, AutogenesisWeb.BuildChannel.Access.roster_members(build), identity, owner_today(build), AutogenesisWeb.BuildChannel.Support.decode_ast(build))
    |> Autogenesis.GuestPrivacy.gate_rsvp(build, identity)
    # CHECK-IN: the viewer's OWN code, added after the gate because it is
    # nobody else's to see or strip. Nil when check-in is off.
    |> then(fn
      %{} = payload ->
        payload
        |> Map.put("check_in", Autogenesis.CheckIns.guest_payload(build, identity))
        |> Autogenesis.CheckIns.mark_here(build, identity)
        |> put_own_calendar(build, identity)
        # UX-AUDIT-2 M5: the viewer's own thread with the hosts, for the
        # card's "Message the host" / "The host answered" line and their
        # Messages tab (MESSAGES-PLAN: "Host", or "Hosts" when `hosts` > 1).
        |> Map.put("host_thread", identity && own_host_thread(build, to_string(identity)))
        # UX-AUDIT-3 M6: on a series, a guest can answer for every round.
        # `every_offered` draws the choice; `every` is the viewer's own.
        |> Map.put("every_offered", Map.get(build, :lifecycle) == "recurring")
        |> Map.put("every", Autogenesis.StandingRsvps.on?(build.id, identity))
        # UX-AUDIT-7 H3: their standing yes has gone dormant – the platform has
        # stopped answering for them because they have not opened the event for
        # a run of rounds. They are still a regular and still in their place in
        # line; the card asks, and one tap starts it again.
        |> Map.put("every_dormant", Autogenesis.StandingRsvps.dormant?(build.id, identity))
      other -> other
    end)
  rescue
    e ->
      Logger.warning("rsvp_payload failed for build #{build.id}: #{Exception.message(e)}")
      nil
  end

  # UX-AUDIT-2 H2: THE VIEWER'S OWN CALENDAR LINK, ON THEIR ANSWER. A
  # signed-in guest's only "Add to calendar" was a snackbar that showed for a
  # few seconds after they tapped Going; the link guest's bar kept one on
  # screen. Now it sits on the answer itself, for everybody coming or maybe
  # coming – `ics_url_for/2` is already per viewer (a private event's claim,
  # the street for an admitted guest). Added after the gate: nobody else's.
  defp put_own_calendar(%{"mine" => %{"status" => s} = mine} = payload, build, identity)
       when s in ["going", "maybe"] do
    if mine["approval"] in ["pending", "declined"] do
      payload
    else
      case Autogenesis.GuestPrivacy.ics_url_for(build, identity) do
        url when is_binary(url) and url != "" -> Map.put(payload, "ics_url", url)
        _ -> payload
      end
    end
  rescue
    _ -> payload
  end

  defp put_own_calendar(payload, _build, _identity), do: payload

  # The viewer's own line to the hosts, with how many hosts it reaches (the
  # guest's Messages tab says "Host" or "Hosts"). Nil when they never wrote.
  defp own_host_thread(build, key) do
    case Autogenesis.HostMessages.summary(build.id, key) do
      %{} = s -> Map.put(s, "hosts", length(Autogenesis.HostChat.team_ids(build)))
      _ -> nil
    end
  end

  # The headcount_target mirror (HOST-PLAN §1c): the internal surface always,
  # plus the caller's own surface when it differs (an external-tier fork).
  # Takes a SOCKET or an rsvp context map (see `write_rsvp/6`) — both answer
  # the one question it asks, which is which state surface to mirror onto.
  def mirror_headcount(%Phoenix.Socket{} = socket, build) do
    Autogenesis.Rsvps.mirror_headcount(build, ["internal", AutogenesisWeb.BuildChannel.Writes.socket_surface(socket)])
  end

  def mirror_headcount(%{} = ctx, build) do
    Autogenesis.Rsvps.mirror_headcount(build, ["internal", Map.get(ctx, :surface) || "internal"])
  end

  # RSVP gate: a named guest counts as reachable once they left an email.
  def participant_reachable?(%Autogenesis.Sandbox.Participant{} = p),
    do: Autogenesis.Sandbox.Participant.reachable?(p)

  def participant_reachable?(_), do: false

  def broadcast_build(build_id, message) do
    result = Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build_id}", message)

    if is_tuple(message) and tuple_size(message) > 0 and elem(message, 0) in @fact_bearing do
      Autogenesis.EventFacts.changed(numeric_build_id(build_id))
      # ASSISTANT-BLUEPRINT §4.4: and Mimi's own lane, on the same signal the
      # alerts ride – she acts when something changes, not at 9 tomorrow.
      Autogenesis.Workers.MimiLane.signal(numeric_build_id(build_id))

      # ALERTS-PLAN §2.5: the room's two SETTLING kinds hang here for the same
      # reason the alerts do — ten answers in a minute is one count, and this
      # is the only place that sees all ten. `Room.touched/2` maps the tag; a
      # tag it has no kind for is a no-op.
      Autogenesis.Room.touched(numeric_build_id(build_id), elem(message, 0))
      # …and the hosts' "who answered" line settles on the same tag.
      Autogenesis.HostNews.touched(numeric_build_id(build_id), elem(message, 0))
    end

    result
  end

  defp numeric_build_id(id) when is_integer(id), do: id

  defp numeric_build_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp numeric_build_id(_), do: nil

  def broadcast_rsvp_changed(build_id) do
    broadcast_build(build_id, {:rsvp_changed, build_id})
  end

  # The answerer's OWN home rail carries their answer (`my_rsvp`); an account
  # member's rail re-lists the moment it changes — theirs, the host's
  # answer-for-them, or an approval. Participants have no rail.
  def notify_rail(build, member_key) do
    case Integer.parse(to_string(member_key)) do
      {uid, ""} ->
        Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_builds_#{uid}", {:rail_changed, build})

      _ ->
        :ok
    end
  end

  def roster_member?(build, key) do
    Enum.any?(AutogenesisWeb.BuildChannel.Access.roster_members(build), &(to_string(&1["user_id"]) == key))
  end

  # A fact write that moved the platform's vote block (`GroupPicks.sync/3`
  # grafts it into an open draft too) tells the owner's draft view, the same
  # push `set_group_picks` sends. Without it an owner looking at their draft
  # keeps seeing a vote the lock-in already took off until they reopen it.
  def push_draft_if_open(build_id) do
    with true <- Autogenesis.Builds.Draft.active?(build_id),
         json when is_binary(json) <- Autogenesis.Builds.Draft.ast_json(Autogenesis.Builds.Draft.get(build_id)),
         {:ok, ast} when is_map(ast) <- Jason.decode(json) do
      broadcast_build(
        build_id,
        {:draft_changed, %{build: Autogenesis.Sandbox.get_build!(build_id), ast: ast, can_undo: true, can_redo: false}}
      )
    end

    :ok
  rescue
    _ -> :ok
  end

  # TIME-SHAPE-PLAN §2 telemetry: a page restore, and whether bringing it in
  # line with the facts changed anything (a vote put back or taken off). An
  # undo/redo step is only counted when it did.
  def track_restore(build, user_id, path, before_json, after_json) do
    Autogenesis.Funnel.track("version_restored", %{
      user_id: if(is_integer(user_id), do: user_id),
      build_id: build.id,
      props: %{"path" => path, "votes_changed" => before_json != after_json, "lifecycle" => build.lifecycle}
    })
  end

  # "Today" as the EVENT reckons it — its own zone, else the organizer's
  # captured offset, else UTC. One rule, in `Occurrence.event_today/1`, so the
  # RSVP's close, the serializer's span day and the sweeper's milestones
  # cannot answer "what day is it" differently (audit review, Sep 19 2026).
  def owner_today(build), do: Autogenesis.Occurrence.event_today(build)
end
