defmodule AutogenesisWeb.BuildChannel.Hosting do
  @moduledoc """
  Helpers behind host tooling: the Run it desk, co-hosts and event details, photo approval, and the waitlist.

  Split out of `AutogenesisWeb.BuildChannel` (CLEANUP-PLAN, section 7). Every
  `handle_in/3` and `handle_info/2` clause stays in the channel, in its original
  order; these are the private helpers they call.
  """

  require Logger
  alias Autogenesis.Sandbox

  def host_desk_reply(socket) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    # MANAGER-PLAN §4: co-hosts see the desk and may tap a suggestion's
    # "Do it" within their own permissions. Handing jobs to Mimi is the
    # owner's, and co-hosts' only while the owner allows it
    # (Manager.may_hand_over?/2); the page switch is the owner's alone.
    if AutogenesisWeb.BuildChannel.Writes.host?(socket.assigns[:user_id], build) do
      desk =
        Autogenesis.EventBrief.desk(build.id,
          today: AutogenesisWeb.BuildChannel.Components.owner_today(build),
          # RUNNING-PLAN §3: whose alerts to fold in. A rule belongs to one
          # person, so a co-host's desk shows their own and never the owner's.
          viewer: socket.assigns[:user_id]
        )

      # RUNNING-PLAN §1: the desk computes "running" against the OWNER, because
      # EventBrief.desk_from/6 has no viewer. A co-host's own alerts are theirs,
      # so the rows are recomputed here for whoever is actually looking.
      desk =
        desk
        |> Map.put("running", Autogenesis.Running.list_json(build, socket.assigns[:user_id]))
        # RUN-IT-PLAN part 2, §C: the topics Mimi's jobs is grouped by.
        |> Map.put("areas", Autogenesis.Running.areas())
        # §3b: the composer's empty state — what Mimi already watches, so a
        # host never authors an alert for a fact that is already covered.
        |> Map.put("watched", Autogenesis.Running.already_watched(build))
        # §1b: ONE history, every AutomationLog kind, each entry labelled with
        # the row above that produced it. "What Mimi did" used to read three of
        # nineteen kinds.
        |> Map.put("ran", Autogenesis.Running.log(build.id))
        # UX-AUDIT-10 M1: the sentences the PAGE sends when somebody taps
        # something. They belong to no job – a person's tap causes them – so
        # they are listed with the other standing notices in "What guests get"
        # rather than in "Runs by itself", whose whole contract is that nothing
        # in it needs a tap.
        |> Map.put("page_words", Autogenesis.Automations.page_sends(build.id))

      # RUN-IT-PLAN §2: the examples that rotate through the ask box, read off
      # this event's own facts and rows. The facts read rides the same
      # ReadScope snapshot the desk was built from.
      facts = Autogenesis.EventBrief.build(build.id, today: AutogenesisWeb.BuildChannel.Components.owner_today(build), viewer: socket.assigns[:user_id])
      desk = Map.put(desk, "hints", Autogenesis.DeskAsks.for_build(build, desk, facts))

      # MESSAGES-PLAN (owner, Sep 25 2026): a row's "Nudge" opens the one
      # composer with written-out words in it, ready to edit – the wording the
      # old nudge sheet fell back on, with no model call.
      desk = Map.update(desk, "rows", [], &with_nudge_words(&1, build, facts))

      # ASSISTANT-BLUEPRINT §3: the handling card, Needs you, Coming up, Done,
      # and every job with its position – the app draws, it no longer works
      # any of it out.
      desk = Map.merge(desk, AutogenesisWeb.BuildChannel.Mimi.desk_parts(build, desk, facts, desk["running"], socket.assigns[:user_id]))
      # Every question waiting on the host gets its saved answer picked, once,
      # in the background – the row shows the words ready next time.
      Autogenesis.Answers.ensure_matches(build, Map.get(facts, :open_questions, []))

      {:reply, {:ok, %{"desk" => desk}}, socket}
    else
      {:reply, {:error, %{code: "forbidden"}}, socket}
    end
  end

  # Each "nudge" row's action gains `draft`: the written-out words for its
  # topic (`NudgeDrafter.wording/3`). A row that already carries words keeps
  # them. Public for the test.
  def with_nudge_words(rows, build, facts) when is_list(rows) do
    when_line = Map.get(facts, :when_line)

    Enum.map(rows, fn
      %{"action" => %{"kind" => "nudge"} = action} = row when not is_map_key(action, "draft") ->
        put_in(row, ["action", "draft"], Autogenesis.NudgeDrafter.wording(build, action, when_line))

      row ->
        row
    end)
  end

  def with_nudge_words(rows, _build, _facts), do: rows

  # The roster's unified id for whoever is on this socket: an account id as a
  # string, or the participant token. Same key `Rsvps.member_keys/2` and
  # `BuildMessages.Message.sender_key/1` speak.
  def viewer_member_key(socket) do
    cond do
      is_integer(socket.assigns[:user_id]) -> to_string(socket.assigns[:user_id])
      is_binary(socket.assigns[:guest_id]) and socket.assigns[:guest_id] != "" -> socket.assigns[:guest_id]
      true -> nil
    end
  end

  def host_display_name(build) do
    # TEAMS-PLAN §2: the team, on a team event.
    case Autogenesis.Teams.host_id(build) && Autogenesis.Accounts.get_user(Autogenesis.Teams.host_id(build)) do
      %Autogenesis.Accounts.User{} = u -> Autogenesis.Accounts.User.signature_name(u)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc """
  Tell the OTHER hosts that one of them did something big to the event –
  "Sam called off Taco Night". A co-host may now call it off or put it back on,
  and the owner must never learn that from a guest. The one who did it is not
  told what they just did.
  """
  def tell_other_hosts(build, actor_id, sentence, kind) do
    {who, _font, _emoji, _url} = AutogenesisWeb.BuildChannel.Writes.member_identity(actor_id)
    who = if is_binary(who) and who != "", do: who, else: "A host"

    [build.owner_id | Autogenesis.Sandbox.cohost_user_ids(build.id)]
    |> Enum.filter(&(is_integer(&1) and &1 != actor_id))
    |> Enum.uniq()
    |> Enum.each(&Autogenesis.HostNotify.user(&1, build, "#{who} #{sentence}", %{"kind" => kind, "by" => actor_id, "_from" => actor_id}))
  rescue
    _ -> :ok
  end

  @doc "\"owner\" or \"cohost\" – who acted, for a funnel row."
  def acted_by(build, user_id), do: if(user_id == build.owner_id, do: "owner", else: "cohost")

  @doc "Who handed what to Mimi, so a co-host's use of the switches is visible."
  def track_handover(build, user_id, door, params) do
    Autogenesis.Funnel.track("mimi_jobs_set", %{
      user_id: user_id,
      build_id: build.id,
      props: %{
        "door" => door,
        "by" => acted_by(build, user_id),
        "keys" => params |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort() |> Enum.join(",")
      }
    })
  end

  def notify_cohost(build, account_id, by_user_id) do
    {who, _font, _emoji, _url} = AutogenesisWeb.BuildChannel.Writes.member_identity(by_user_id)
    who = if is_binary(who) and who != "", do: who, else: "The host"

    Autogenesis.Notifications.deliver(
      %{id: nil, user_id: account_id, build_id: build.id, channels: ["push"]},
      %{
        rule_id: nil,
        origin: :others,
        user_id: account_id,
        build_id: build.id,
        topic: "cohost_added",
        message: "#{who} made you a co-host of #{build.title} – you run it together now: blasts, the guest list, the event itself, calling it off.",
        data: %{"kind" => "cohost_added"},
        from_user_ids: [by_user_id]
      }
    )
  rescue
    e -> Logger.warning("cohost notification failed: #{Exception.message(e)}")
  end

  def current_motif_id(build) do
    case Map.get(build, :motif) do
      %{"id" => id} -> id
      _ -> nil
    end
  end

  # What the bank ranks on. The same facts `MotifRunner.brief/2` gathers, and
  # the same `seed`, so the strip a host sees is the one the create-time pick
  # came out of rather than a different ordering of the same bank.
  def bank_brief(build) do
    %{
      title: build.title,
      prompt: build.prompt,
      archetype: build.archetype,
      seed: build.id
    }
  end

  @doc """
  NOTHING ON THE PAGE IS LIVE UNTIL SAVED (owner, Sep 24 2026 – UX-AUDIT-11
  H1/H2). Every artwork field (`motif`, `motif_variant`, `cover_height`,
  `motif_display`) waits in the owner's draft, whichever door it came
  through – the Look sheet in edit mode, or an Ask Mimi card on the desk. A
  draft is opened for it when there is none.

  THE ONE EXCEPTION IS THE COVER PICTURE (owner, same day): pinning it goes
  live at once, because a host wants to back out and see it on their home.
  It carries `motif_variant: "photo"` with it, so the pin decides both, and
  anything staged for either leaves the draft.

  `socket` says who is looking. In an edit session (edit mode, or the Make it
  yours dock) the reply is the event as the owner's draft shows it. Anywhere
  else the owner keeps seeing the live event: the change is only named on the
  desk's waiting row (`Draft.note_waiting/2`), and the reply says `waiting`.
  """
  def write_look(build, attrs, socket) when is_map(attrs) do
    # THE STRIP IS NOT PAGE CONTENT (owner, Sep 25 2026): the held looks and
    # the host's saved drawings are their own tooling, so they are written to
    # the row at once and never wait in the draft – a Save must not put back a
    # strip older than the one the host is looking at.
    {held, attrs} = Map.split(attrs, [:motif_options])

    with {:ok, build} <- write_held(build, held) do
      write_staged(build, attrs, socket)
    end
  end

  defp write_held(build, held) when map_size(held) == 0, do: {:ok, build}

  defp write_held(build, held),
    do: build |> Sandbox.Build.motif_changeset(held) |> Autogenesis.Repo.update()

  defp write_staged(build, attrs, socket) do
    changeset = Sandbox.Build.motif_changeset(build, attrs)

    # A field set back to what the event already wears leaves the draft: a
    # host picking the live drawing back must not keep the one staged over it.
    back = for {k, _} <- attrs, not Map.has_key?(changeset.changes, k), do: to_string(k)
    if back != [] and changeset.valid?, do: Autogenesis.Builds.Draft.unstage_look(build.id, back)

    cond do
      not changeset.valid? ->
        {:error, changeset}

      Map.has_key?(changeset.changes, :cover_image) ->
        with {:ok, updated} <- Autogenesis.Repo.update(changeset) do
          Autogenesis.Builds.Draft.unstage_look(build.id, ~w(cover_image motif_variant cover_focus cover_credit cover_ratio))
          # A new picture's point is found in the background (Sep 27 2026).
          Autogenesis.CoverFocus.ensure(updated)
          Autogenesis.Cover.release_replaced(build, updated)
          Autogenesis.ShareArt.warm_later(updated.id)
          {:ok, if(in_session?(socket), do: with_staged_look(updated), else: updated)}
        end

      # Everything asked for is what the event already wears: nothing waits.
      changeset.changes == %{} ->
        {:ok, if(in_session?(socket), do: with_staged_look(build), else: build)}

      true ->
        Autogenesis.Builds.Draft.put_look(build.id, changeset.changes)
        # Read by `with_motif_owner/2`: the reply says "staged", so the app
        # turns Save on.
        Process.put(:look_staged, true)

        if in_session?(socket) do
          {:ok, with_staged_look(build)}
        else
          Autogenesis.Builds.Draft.note_waiting(build.id, look_label(changeset.changes))
          Process.put(:look_waiting, true)
          {:ok, build}
        end
    end
  end

  @doc "Is this socket in the owner's edit session (edit mode, or the Make it yours dock)?"
  def in_session?(socket), do: socket.assigns[:draft_session] == true

  # What the desk's waiting row names ("… is waiting in your edits").
  defp look_label(changes) do
    cond do
      Map.has_key?(changes, :motif) -> "New artwork"
      Map.has_key?(changes, :motif_variant) -> "The artwork's style"
      Map.has_key?(changes, :cover_height) -> "The picture's height"
      Map.has_key?(changes, :motif_display) -> "The words on the artwork"
      Map.has_key?(changes, :motif_display_style) -> "How the words on the artwork sit"
      true -> "A change to the artwork"
    end
  end

  @doc """
  The owner's view of the event while a draft is open: the staged artwork
  laid over the saved row. Guests never get this – they see the event as it
  was until Save.
  """
  def with_staged_look(build) do
    case Autogenesis.Builds.Draft.look(Autogenesis.Builds.Draft.get(build.id)) do
      look when map_size(look) == 0 -> build
      look -> Ecto.Changeset.apply_changes(Sandbox.Build.motif_changeset(build, look))
    end
  rescue
    _ -> build
  end

  # A draft staged before Sep 25 2026 can still hold a strip. It is folded
  # into the row's rather than written over it, so a drawing saved since is
  # not lost at Save.
  defp held_on_row(build, %{"motif_options" => staged} = look) when is_list(staged) do
    held =
      ((Map.get(build, :motif_options) || []) ++ staged)
      |> Enum.filter(&is_map/1)
      |> Enum.uniq_by(& &1["id"])

    Map.put(look, "motif_options", held)
  end

  defp held_on_row(_build, look), do: look

  @doc """
  Save: write the staged artwork to the event, before the page ships. Adds
  the fresh build detail to the publish reply so the owner's copy updates.
  """
  def publish_staged_look(build, draft, socket, facts) do
    look = held_on_row(build, Autogenesis.Builds.Draft.look(draft))

    if map_size(look) == 0 do
      facts
    else
      case build |> Sandbox.Build.motif_changeset(look) |> Autogenesis.Repo.update() do
        {:ok, updated} ->
          Autogenesis.Builds.Draft.drop_look(build.id)
          %{facts | reply: Map.put(facts.reply, "build", AutogenesisWeb.BuildChannel.Writes.gated_detail(updated, socket))}

        _ ->
          facts
      end
    end
  end

  @doc """
  Save: write the rows changed with Edit list in Make it yours, one op at a
  time onto the live rows (`Autogenesis.Builds.Draft.list_ops/1`), and tell
  every open screen. Returns how many landed. An op whose row has gone since
  is skipped – the rest still land.
  """
  def publish_staged_rows(build, draft, user_id) do
    case Autogenesis.Builds.Draft.list_ops(draft) do
      [] ->
        0

      ops ->
        ast = AutogenesisWeb.BuildChannel.Support.decode_raw_ast(Autogenesis.Builds.Draft.ast_json(draft) || build.raw_code)

        landed =
          Enum.reduce(ops, {0, nil}, fn op, {n, last} ->
            case Autogenesis.HostEditors.write(build.id, ast, "internal", Autogenesis.Builds.Draft.op_plan(op), user_id) do
              {:ok, state} -> {n + 1, state}
              _ -> {n, last}
            end
          end)

        Autogenesis.Builds.Draft.drop_list_ops(build.id)

        case landed do
          {n, %{} = state} ->
            AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:app_state_changed, "internal", state})
            n

          {n, _} ->
            n
        end
    end
  rescue
    _ -> 0
  end

  # (Named for when the artwork was the owner's; every host's since Sep 26
  # 2026, UX-AUDIT-12 – the page and its look are the co-hosts' too.)
  def with_motif_owner(socket, fun) do
    build = Sandbox.get_build!(socket.assigns.build_id)

    if AutogenesisWeb.BuildChannel.Writes.editor?(socket.assigns[:user_id], build) do
      Process.delete(:look_staged)
      Process.delete(:look_waiting)

      case fun.(build) do
        {:ok, updated} ->
          {:reply,
           {:ok,
            %{
              "build" => AutogenesisWeb.BuildChannel.Writes.gated_detail(updated, socket),
              # WALK-LOG journey 7: it waits in the draft – the app turns Save on.
              "staged" => Process.delete(:look_staged) == true,
              # Outside edit mode it waits too, and the host keeps seeing the
              # live event – the card says where it went.
              "waiting" => Process.delete(:look_waiting) == true
            }}, socket}

        {:error, message} when is_binary(message) ->
          {:reply, {:error, %{code: "motif_failed", message: message}}, socket}

        _ ->
          {:reply, {:error, %{code: "motif_failed", message: "Could not change the artwork."}},
           socket}
      end
    else
      {:reply, {:error, %{code: "forbidden", message: "Only a host can change the artwork."}},
       socket}
    end
  end

  # "This cannot be undone" is a warning; naming what is there is a fact, and
  # the fact is what makes the alternative obvious.
  def reset_refusal(counts) do
    parts =
      [
        {counts.photos, "photo", "photos"},
        {counts.messages, "message", "messages"},
        {counts.guests, "guest", "guests"}
      ]
      |> Enum.filter(fn {n, _, _} -> n > 0 end)
      |> Enum.map(fn {n, one, many} -> "#{n} #{if n == 1, do: one, else: many}" end)

    "This event has already happened and " <>
      Enum.join(parts, ", ") <>
      " would go with it. Use \"Run it again\" instead – you get a fresh copy and this one stays as it was."
  end

  # ── ANNOUNCE-PLAN §1/§3/§4 ────────────────────────────────────────────────
  #
  # What the audience has not been told, as it rides back on the reply to the
  # save that caused it. nil when there is nothing owed. Both callers are
  # already host-gated, which is why this can be computed here at all: the
  # pending notice is host business, and it never joins `build_detail` where
  # every viewer would see it.
  @doc """
  The `announce` key for a write's reply: present only when THIS write moved
  something guests hold (the date, the time, the place, the link).

  WALK (Sep 23 2026): every save carried whatever notice was owed, so after
  one "Not now" to a moved date, turning check-in on asked "Tell everyone?"
  again, and so did the next unrelated save. The ask belongs to the save that
  made the change; after "Not now" the desk row (the `announce` watcher) is
  where it waits. Absent rather than nil, so a date save followed by a
  details save in the same sheet keeps the first reply's answer
  (`_readAnnounce` only reads a key that is there).
  """
  def announce_reply(before, updated) do
    if Autogenesis.Announce.snapshot(before) == Autogenesis.Announce.snapshot(updated) do
      %{}
    else
      # The same save's other consequence: lines of the event's own words
      # that still name the old day, time or place, rewritten, for the host
      # to keep or leave (`StaleWords`). Only when there are any.
      case Autogenesis.StaleWords.offer(updated) do
        [_ | _] = lines -> %{"announce" => announce_block(updated), "words" => lines}
        _ -> %{"announce" => announce_block(updated)}
      end
    end
  end

  def announce_block(build) do
    case Autogenesis.Announce.pending(build) do
      nil ->
        nil

      p ->
        %{
          "id" => p.id,
          "changes" => p.changes,
          "draft" => p.draft,
          "audience" => p.audience,
          "count" => p.count,
          "line" => p.line,
          "first_day" => Map.get(p, :first_day) == true,
          # Handed to Mimi (the `announce` family): she sends it herself a few
          # minutes after the last edit, so the save says so instead of asking.
          "auto" => Autogenesis.Announce.auto?(build),
          "auto_minutes" => Autogenesis.Announce.auto_delay_minutes()
        }
    end
  rescue
    _ -> nil
  end

  # ── TIME-SHAPE-PLAN §1: fact changes from words ─────────────────────────

  # Any host may change the facts, including who can get in; what kind of
  # event it is stays the owner's, as it is at every other writer of it.
  def fact_change_gate(socket, build, raw) do
    user_id = socket.assigns[:user_id]

    cond do
      not AutogenesisWeb.BuildChannel.Writes.host?(user_id, build) ->
        {:forbidden, "Only a host can change the event."}

      Autogenesis.FactChange.owner_only?(Map.new(raw, fn {k, v} -> {to_string(k), v} end)) and
          not AutogenesisWeb.BuildChannel.Writes.owner?(user_id, build) ->
        {:forbidden, "Only the host who made the event can change that."}

      true ->
        :ok
    end
  end

  # A details save counts as a fact change only for the fields the fact
  # vocabulary names (place, time, cost, spots) – photo approval or guest
  # privacy saved from the same sheet are settings, not the event's facts.
  def track_details_save(before, updated, user_id, door) do
    # PUBLIC-PAGE-PLAN: on or off the host's public page, and through which
    # door (settings | ask_mimi | desk).
    was_public = Map.get(before, :share_with) == "everyone"
    now_public = Map.get(updated, :share_with) == "everyone"

    if was_public != now_public do
      Autogenesis.Funnel.track("public_page_set", %{
        user_id: user_id,
        build_id: Map.get(updated, :id),
        props: %{"on" => now_public, "door" => door}
      })
    end

    if Map.get(before, :check_in_public) != Map.get(updated, :check_in_public) do
      Autogenesis.Funnel.track("check_in_visibility_set", %{
        user_id: user_id,
        build_id: Map.get(updated, :id),
        props: %{"public" => Map.get(updated, :check_in_public) == true, "door" => door}
      })
    end

    if Map.get(before, :check_in) != Map.get(updated, :check_in) do
      Autogenesis.Funnel.track("check_in_set", %{
        user_id: user_id,
        build_id: Map.get(updated, :id),
        props: %{"on" => Map.get(updated, :check_in) == true, "door" => door}
      })
    end

    # DAYS-AND-SLOTS-PLAN §E: a day's own door and a day's own limit, each
    # counted when it moves (how many days the host counts, not which).
    track_per_day(before, updated, user_id, door)

    pairs = [
      {"start_time", :start_time},
      {"end_time", :end_time},
      {"place", :location},
      {"cost", :cost_per_person},
      {"capacity", :capacity}
    ]

    changed =
      for {key, field} <- pairs, Map.get(before, field) != Map.get(updated, field), into: %{}, do: {key, true}

    if map_size(changed) > 0,
      do: Autogenesis.FactChange.track("fact_change_applied", before, user_id, changed, %{"door" => door})

    :ok
  rescue
    _ -> :ok
  end

  defp track_per_day(before, updated, user_id, door) do
    was = Map.get(before, :per_day) || %{}
    now = Map.get(updated, :per_day) || %{}
    pick = fn m, k -> m |> Enum.filter(fn {_d, e} -> is_map(e) and Map.has_key?(e, k) end) |> Map.new(fn {d, e} -> {d, e[k]} end) end

    for {event, k} <- [{"check_in_days_set", "door"}, {"day_capacity_set", "capacity"}],
        pick.(was, k) != pick.(now, k) do
      Autogenesis.Funnel.track(event, %{
        user_id: user_id,
        build_id: Map.get(updated, :id),
        props: %{"days" => map_size(pick.(now, k)), "door" => door}
      })
    end

    :ok
  end

  @fact_doors ~w(settings next_up ask_mimi edit_box)

  @doc "The door a fact change came through, for telemetry; anything else is unknown."
  def fact_door(%{"door" => d}) when d in @fact_doors, do: d
  def fact_door(_), do: "unknown"

  # One `fact_change_refused` row per refusal, with the code the client got.
  def track_fact_refusal(reply, build, user_id, raw, door, step) do
    code =
      case reply do
        {:forbidden, _} -> "forbidden"
        {:clone, _} -> "clone"
        {:ok, %{}} -> "same"
        {:error, code, _} when is_binary(code) -> code
        {:error, _} -> "invalid"
        _ -> "failed"
      end

    props = %{"door" => door, "code" => code, "step" => step}
    props = if match?({:clone, _}, reply), do: Map.put(props, "clone_to", elem(reply, 1)), else: props
    change = if is_map(raw), do: Map.new(raw, fn {k, v} -> {to_string(k), v} end)

    Autogenesis.FactChange.track("fact_change_refused", build, user_id, change, props)
  end

  def fact_change_refusal({:forbidden, message}, socket),
    do: {:reply, {:error, %{code: "forbidden", message: message}}, socket}

  def fact_change_refusal({:clone, to}, socket),
    do:
      {:reply,
       {:error,
        %{
          code: "clone",
          shape: to,
          message: "That's a new occasion – run it again as #{Autogenesis.ShapeChange.shape_word(to)} and keep this one as it was."
        }}, socket}

  def fact_change_refusal({:error, "votes_cast", %{"kind" => kind, "votes" => n}}, socket),
    do: {:reply, {:error, %{code: "votes_cast", kind: kind, votes: n, message: "votes_cast"}}, socket}

  def fact_change_refusal({:error, code, message}, socket) when is_binary(code) and is_binary(message),
    do: {:reply, {:error, %{code: code, message: message}}, socket}

  def fact_change_refusal({:error, message}, socket) when is_binary(message),
    do: {:reply, {:error, %{code: "invalid", message: message}}, socket}

  def fact_change_refusal(_other, socket),
    do: {:reply, {:error, %{message: "Couldn't change that – try again."}}, socket}

  # A shape change the page has to follow. The door decides where the rebuild
  # lands: an open edit draft takes it (the owner publishes page and shape
  # together — though the shape itself is already live, the draft is where
  # they are looking), otherwise it goes live like any evolve and is kept in
  # version history. Returns whether a rebuild started.
  # (Its clauses sit together below the Publish helpers.)

  # ── TIME-SHAPE-PLAN §1: staged facts at Publish ─────────────────────────
  #
  # The edit box staged a fact change in the draft ("move it to the 12th");
  # Publish is where it is written — first, before the page ships, through
  # the same `FactChange.apply` Settings and Ask Mimi use, as the owner. The
  # reply then carries the fact lines and the `announce` block, so the client
  # asks "Tell everyone?" exactly as it does after a Settings save.
  #
  # Returns `%{reply: map, held: nil | {facts, rebuilt?}, rebuild: nil | text}`:
  #   * reply   — keys merged into the publish reply ("fact_lines",
  #               "announce", "plan", "round_closed", or "fact_error");
  #   * held    — facts that could NOT be written (votes would be dropped, no
  #               username): the page still publishes, and these go back into
  #               the draft so the change is waiting rather than lost;
  #   * rebuild — a shape written whose page was NOT already rebuilt in the
  #               draft (FactChange.apply never rebuilds): run after the page
  #               ships, never racing it.
  def publish_staged_facts(build, draft, user_id, opts \\ []) do
    facts = Autogenesis.Builds.Draft.facts(draft)
    none = %{reply: %{}, held: nil, rebuild: nil}

    if map_size(facts) == 0 do
      none
    else
      case Autogenesis.FactChange.normalize(build, facts) do
        {:ok, change} when map_size(change) == 0 ->
          # Already true (Settings got there first) — nothing to write.
          Autogenesis.Builds.Draft.drop_facts(build.id)
          none

        {:ok, change} ->
          case Autogenesis.FactChange.apply(build, change, user_id, Keyword.put(opts, :door, "edit_box")) do
            {:ok, updated, info} ->
              Autogenesis.Builds.Draft.drop_facts(build.id)
              Autogenesis.FactChange.track("fact_changes_published", build, user_id, change, %{"held" => false})

              %{
                reply: %{
                  "fact_lines" => Autogenesis.FactChange.describe(build, change),
                  "plan" => if(Map.has_key?(change, "date"), do: Autogenesis.Agenda.plan_shift(build, updated)),
                  "round_closed" => info["round_closed"],
                  # A staged "make it invite-only" landing at Publish asks the
                  # same keep-them question the other doors ask.
                  "link_participants" => info["link_participants"] || 0
                }
                |> Map.merge(announce_reply(build, updated)),
                held: nil,
                rebuild: if(Autogenesis.Builds.Draft.facts_page_rebuilt?(draft), do: nil, else: info["page"])
              }

            {:error, "votes_cast", %{"kind" => kind, "votes" => n}} ->
              held(build, facts, draft, %{"code" => "votes_cast", "kind" => kind, "votes" => n, "message" => "votes_cast"})

            {:error, code, message} when is_binary(message) ->
              held(build, facts, draft, %{"code" => code, "message" => message})

            _ ->
              held(build, facts, draft, %{"code" => "failed", "message" => "Couldn't save the event's details – they're still in your draft."})
          end

        {:clone, to} ->
          held(build, facts, draft, %{
            "code" => "clone",
            "shape" => to,
            "message" => "That's a new occasion – run it again as #{Autogenesis.ShapeChange.shape_word(to)} and keep this one as it was."
          })

        {:error, message} ->
          held(build, facts, draft, %{"code" => "invalid", "message" => message})
      end
    end
  rescue
    e ->
      Logger.warning("publish_staged_facts failed for build #{build.id}: #{Exception.message(e)}")
      %{reply: %{"fact_error" => %{"code" => "failed", "message" => "Couldn't save the event's details – try again."}}, held: nil, rebuild: nil}
  end

  defp held(build, facts, draft, error) do
    # Publish is owner-only, so the owner is who was held back.
    Autogenesis.FactChange.track("fact_changes_published", build, build.owner_id, facts, %{
      "held" => true,
      "code" => error["code"]
    })

    %{
      reply: %{"fact_error" => error, "facts_held" => true},
      held: {facts, Autogenesis.Builds.Draft.facts_page_rebuilt?(draft)},
      rebuild: nil
    }
  end

  # Fold the facts' part into whatever the publish replied. A draft that held
  # only facts which were written reads as published, because it was.
  def with_published_facts({:reply, {status, %{} = body}, socket}, %{reply: extra}) when map_size(extra) > 0 do
    body =
      if status == :ok and Map.get(body, :published) == false and
           (Map.has_key?(extra, "fact_lines") or Map.has_key?(extra, "build")),
        do: Map.put(body, :published, true),
        else: body

    {:reply, {status, Map.merge(body, extra)}, socket}
  end

  def with_published_facts(reply, _facts), do: reply

  # A shape written at Publish whose page the draft never rebuilt: rebuild it
  # LIVE now that the page has shipped. `draft: false` explicitly — a
  # publish-and-keep-editing has already opened the next draft, and this is
  # not part of it.
  def rebuild_after_publish(_build_id, nil), do: false

  def rebuild_after_publish(build_id, instruction) when is_binary(instruction) do
    :ok =
      Autogenesis.Builds.evolve(Sandbox.get_build!(build_id), instruction, %{}, [], [], %{
        draft: false,
        audience: "internal",
        source: "platform"
      })

    true
  rescue
    e ->
      Logger.warning("rebuild_after_publish failed for build #{build_id}: #{Exception.message(e)}")
      false
  end

  def rebuild_for_shape(_build, nil), do: false

  def rebuild_for_shape(build, instruction) when is_binary(instruction) do
    :ok =
      Autogenesis.Builds.evolve(build, instruction, %{}, [], [], %{
        draft: Autogenesis.Builds.Draft.active?(build.id),
        audience: "internal",
        # The platform's own instruction, not the host's words: the edit box's
        # fact detection must never read it back as another change to make.
        source: "platform"
      })

    true
  rescue
    e ->
      Logger.warning("rebuild_for_shape failed for build #{build.id}: #{Exception.message(e)}")
      false
  end

  @doc """
  NEW ARTWORK, asked for – the artwork sheet's "New", an Ask Mimi artwork
  card, and a request typed into Make it yours' Ask box (AI-DOOR audit, Sep
  29 2026) all come through here, so each is held to the same five and the
  same quota. The caller has checked the asker is a host. `:ok` (queued) or
  `{:error, code, message}` in product words.
  """
  def request_motif(build, user_id, prompt) do
    # THE HOST'S FIVE (owner, Sep 25 2026): every drawing is kept, so a full
    # strip asks them to remove one first – a paid drawing is never dropped
    # without them choosing it. Counted with the draft laid over the row, so
    # a drawing waiting in the edits takes its place.
    if Autogenesis.Motif.drawn_count(with_staged_look(build)) >= Autogenesis.Motif.max_drawn() do
      Autogenesis.Funnel.track("artwork_full_refused", %{user_id: user_id, build_id: build.id})
      {:error, "artwork_full", "You have #{Autogenesis.Motif.max_drawn()} drawings saved – remove one to make room."}
    else
      # Each tap is a paid generation, and the runner is deliberately not
      # unique, so the ceiling lives at the door (SpamGuard `:motifs`).
      with :ok <- Autogenesis.SpamGuard.check_generation_quota(:motifs, user_id),
           {:ok, _job} <- Autogenesis.Workers.MotifRunner.enqueue_request(build.id, prompt) do
        :ok
      else
        {:error, msg} when is_binary(msg) -> {:error, "rate_limited", msg}
        _ -> {:error, "motif_failed", "Could not start new artwork."}
      end
    end
  end

  @doc """
  A WHOLE-PAGE REWRITE OWNS THE PAGE while it runs (owner, Sep 29 2026: "for
  a full generation, lets just lock manual edits"). A rewrite answers with a
  whole new page built from the draft it read, so a hand edit made meanwhile
  would be replaced when it lands. Every hand write to the page asks this
  first: nil to go ahead, or the refusal to reply with. The app greys the same
  controls (`draft_rewriting`), so this is the gate behind it, not the UX.
  """
  def page_locked(socket, op) do
    build_id = socket.assigns.build_id

    if Autogenesis.Builds.Draft.rewriting?(build_id) do
      Autogenesis.Funnel.track("rewrite_lock_refused", %{user_id: socket.assigns[:user_id], build_id: build_id, props: %{"op" => op}})

      {:reply,
       {:error, %{code: "page_locked", message: "Mimi is redoing the event – you can edit it again when she's done."}},
       socket}
    end
  end
end
