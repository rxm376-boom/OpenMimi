defmodule Autogenesis.Reuse do
  @moduledoc """
  SKELETON §7: run this event again.

  A host who ran a potluck in March and wants another one in June had two
  options: build it from scratch and lose the page they had tuned, or reuse
  the old one and have June's guests arrive to March's RSVPs, March's dishes
  and March's chat. There was no third option — `Sandbox.clone_template_to_build`
  clones a TEMPLATE, never a build.

  Two shapes, because they answer different questions:

    * `fork/3` — "run it again". A NEW event with the same page, the same
      details and the same shape, and nothing else: no participants, no
      RSVPs, no rows, no messages, no round. The old event survives
      untouched, which matters when it is the record of what happened.
      The host may bring people along (`fork_with/3`), and they arrive as
      INVITATIONS, never as members; the copy remembers its source in
      `forked_from_id`.
    * `reset/2` — "start this one over". The SAME event, its data cleared
      and its guest list emptied. For a page whose link is already out, or
      one the host has pinned somewhere.

  WHAT CARRIES: the AST (with its pointers, its epochs declaration, its
  vibe), the title and icon, every setting that is a decision about the
  occasion (`@carried`, under "more private, never more public"), how Mimi
  helps (`@carried_store`), and the co-hosts as an offer (UX-AUDIT-6 H2).
  `carries/1` says all of it in the words the sheet shows. WHAT DOES NOT:
  anything that is a record of the last run, and the public page. The date deliberately does not carry either — "same again"
  never means "same day", and a stale date is the one field that makes a
  reused page look broken.
  """

  import Ecto.Query, warn: false

  alias Autogenesis.{Collections, PagePhase, Repo, Sandbox}
  alias Autogenesis.Sandbox.Build

  # The tuned facts about the OCCASION that a second run wants to keep.
  # Deliberately not: rsvp_deadline and rsvp_closed (last run's clock),
  # lifecycle_param (last run's date), next_date, round_reset's round.
  # `photo_drop` rides with `guest_privacy` and for the same reason: it is a
  # decision about THIS OCCASION rather than about this instance of it, and a
  # host who took the photo drop off a memorial means it again next year.
  #
  # UX-AUDIT-6 H2: the list used to stop at thirteen, and everything after it
  # went back to the defaults – an invite-only event's copy opened to anyone
  # with the link, a list kept to hosts showed every name again, an online
  # event lost its link. Every setting that is a decision about the occasion
  # now comes along, under ONE rule: A COPY MAY BE MORE PRIVATE THAN THE
  # ORIGINAL, NEVER MORE PUBLIC. So what restricts carries (who can get in,
  # the list gate, the photo check, a closed chat, who may invite), and what
  # shows the event to more people does not: the public page and friends'
  # homes (`share_with`, `open_to_ids`) start off, because the copy is not
  # finished and the host decides when it is (owner, Sep 19 2026). A memory
  # the host kept private stays private; one they made public waits for them.
  # What belongs to one date resets: the deadline, the reveal instant, retro.
  @carried ~w(location cost_per_person cost_currency capacity plus_ones_max
              guest_privacy guest_list photo_drop photo_approval guest_photos check_in check_in_public
              chat_closed invite_policy arrival_note channel join_url time_zone
              payment payment_required round_reset
              setting archetype outcome_kind outcome_target outcome_floor
              start_time end_time)a

  # The per-event Store rows that hold HOW MIMI HELPS on this occasion: the
  # jobs handed to her (`Manager`, `Care`, the chase), the words the host
  # rewrote or switched off (`Words`), what the host paused (`Running`), and
  # the host's own screening rules. Copied as they stand – the copy has the
  # same owner, so the same consent. Never the per-event DIARIES beside them
  # (what was already sent, fired, dismissed), which belong to one run.
  @carried_store ~w(manager auto_care auto_chase words watch_off arc screen_rules screen_blur)


  @doc """
  Run it again: a new event with the same page and none of the history.
  Returns `{:ok, new_build}` — `fork_with/3` is the same act and also says how
  many people were invited.

  `opts` (string or atom keys, all optional):

    * `people` — `"came" | "yes" | "none"` (default `"none"`). Who from THIS
      event is INVITED to the new one. See `people_options/1` for what each
      word means on this event.
    * `lifecycle` / `lifecycle_param` — a different time shape for the copy
      ("again, but we don't know when yet" → `tbd`). Validated through
      `Build.lifecycle_changeset/2` BEFORE anything is created, so a bad shape
      makes nothing rather than half an event. Omitted: today's carry rule.
    * `waitlist` — `true` also invites everyone still waiting for a spot
      (`waitlist_contacts/1`), on top of whichever `people` was picked.
    * `stock` — `"left"` keeps what was left of each thing for sale instead of
      starting it full again (the default, `"full"`), on a shop whose stock
      knows what it started with (the host's option, Oct 10 2026).
    * `lots` — `"none"` starts an auction's copy with no lots instead of
      bringing the unsold ones, as posted (the default, `"unsold"`;
      `Autogenesis.Lots`). Sold lots never come along.
  """
  def fork(source, user_id, opts \\ %{})

  def fork(%Build{} = source, user_id, opts) when is_integer(user_id) do
    case fork_with(source, user_id, opts) do
      {:ok, new_build, _people} -> {:ok, new_build}
      other -> other
    end
  end

  def fork(_, _, _), do: {:error, "Authentication required"}

  # `ordered` (WALKS-37-40-PLAN §4): on a shop the people are the buyers –
  # "who came" means nothing at a bake sale.
  @people ~w(came yes none ordered)

  @doc "The answers to \"who comes along\"."
  def people_choices, do: @people

  # Every option `fork_with/3` reads, in one place: the channel's fork_event
  # and the desk's Do it again both pass exactly these through. Each door
  # used to keep its own list, and the channel's never gained "stock" or
  # "lots", so the host's Keep what's left and Start with none were dropped
  # on the way and the defaults won (MANUAL-LIFECYCLE-AUDIT F45).
  @fork_options ~w(people waitlist stock lots lifecycle lifecycle_param)

  @doc "The option keys a door passes to `fork_with/3`."
  def fork_options, do: @fork_options

  # One tap must never turn into an unbounded mail run — the same reasoning as
  # `Invites.invite_friends/2`'s cap, at the same number.
  @carry_cap 100

  @doc """
  `fork/3`, returning `{:ok, new_build, %{invited:, skipped:}}`.

  INVITE, DON'T ADD. Carried people go through `Invites.send/4` — the normal
  invite path, refused there for the normal reasons — so each of them gets an
  invitation they accept like any other and nobody is silently made a member
  of an event they did not agree to. The invitation is the platform's own
  template; no model-written word reaches a guest from here.
  """
  def fork_with(source, user_id, opts \\ %{})

  def fork_with(%Build{} = source, user_id, opts) when is_integer(user_id) do
    opts = if is_map(opts), do: opts, else: %{}
    people = opt(opts, :people) || "none"
    shape = shape_override(opts)
    waitlist? = opt(opts, :waitlist) in [true, "true"]
    stock = if opt(opts, :stock) == "left", do: "left", else: "full"
    lots = if opt(opts, :lots) == "none", do: "none", else: "unsold"

    cond do
      people not in @people ->
        {:error, "Pick who comes along: the people who came, everyone who said yes, the people who ordered, or nobody."}

      match?({:error, _}, shape) ->
        shape

      true ->
        with {:ok, fresh, invited} = ok <- do_fork(source, user_id, people, shape, waitlist?, {stock, lots}) do
          # MODERATION/TIME-SHAPE telemetry: the one clone lane Funnel never
          # saw. Who came along, how many invitations went, and what kind of
          # event the copy became against what it was copied from.
          Autogenesis.Funnel.track("build_cloned", %{
            user_id: user_id,
            build_id: fresh.id,
            props: %{
              "source" => "run_it_again",
              "door" => opt(opts, :door) || "settings",
              "people" => people,
              "waitlist" => waitlist?,
              "stock" => stock,
              "lots" => lots,
              "invited" => invited.invited,
              "skipped" => invited.skipped,
              "shape_from" => source.lifecycle || "none",
              "shape_to" => fresh.lifecycle || "none",
              "source_over" => Autogenesis.ShapeChange.over?(source, Autogenesis.FactChange.owner_today(source))
            }
          })

          ok
        end
    end
  end

  def fork_with(_, _, _), do: {:error, "Authentication required"}

  defp do_fork(source, user_id, people, shape, waitlist?, carry) do
    attrs = %{
      "prompt" => source.prompt,
      "raw_code" => source.raw_code,
      "title" => source.title,
      "icon" => source.icon || "✨",
      "owner_id" => user_id
    }

    # The source link rides the INSERT, never the cast: nothing a client sends
    # can claim an event is somebody's copy.
    insert =
      %Build{}
      |> Build.changeset(attrs)
      |> Ecto.Changeset.put_change(:forked_from_id, source.id)

    with {:ok, new_build} <- Repo.insert(insert),
         :ok <- carry_details(source, new_build),
         :ok <- carry_access(source, new_build),
         :ok <- carry_jobs(source, new_build),
         :ok <- carry_motif(source, new_build),
         :ok <- carry_words(source, new_build, carry) do
      Autogenesis.Builds.sync_schedules(new_build.id, source.raw_code)

      case shape do
        {:override, lifecycle, param} ->
          # MULTIDAY-PLAN §1: A SEVERAL-DAY EVENT'S COPY IS STILL SEVERAL DAYS.
          # Every other date writer passes `last_day:`; this one did not, so a
          # Fri–Sun lake weekend run again next month came back as ONE DAY –
          # the Rsvp stopped asking which days, the .ics covered one, and the
          # page copied across still described a weekend. The new first day
          # carries the same length (`Occurrence.carried_end/2`).
          Sandbox.set_lifecycle(new_build.id, lifecycle, param, last_day: carried_span(source, lifecycle, param))

        :carry ->
          # The time shape carries; its PARAMETER does not. A recurring series
          # keeps its cadence (that IS the shape); a dated event becomes a dated
          # event with no date, which is what the host is about to set.
          if source.lifecycle do
            # `tbd` joins recurring here: its param is the SHAPE being decided,
            # which a copy of the event is still deciding. Dropping it turned a
            # fork of "which night do we practise" into "which day is it".
            param =
              if source.lifecycle in ["recurring", "tbd"], do: source.lifecycle_param, else: nil
            Sandbox.set_lifecycle(new_build.id, source.lifecycle, param)
          end
      end

      # GROUP-PICKS: the page came across whole, so a vote it had is already
      # there; this only adds one a still-deciding source never carried.
      Autogenesis.GroupPicks.sync(new_build.id, user_id)

      Sandbox.add_member(new_build, user_id, "owner_copy")

      # TEAMS-PLAN §2: a copy of a team's event is the team's too, when the
      # person running it again is still on the team – its organizers seated
      # as on every team event, which is why they are not asked again below.
      if is_integer(source.team_id), do: Autogenesis.Teams.declare_on_create(new_build.id, user_id, source.team_id)

      fresh = Sandbox.get_build!(new_build.id)

      # LAST, so the invitation describes the finished copy — its details, its
      # shape and its artwork — rather than a row halfway through being made.
      asked = carry_cohosts(source, fresh, user_id)
      invited = invite_people(source, fresh, user_id, people, waitlist?, asked)
      {:ok, fresh, invited}
    end
  end

  defp opt(opts, key) do
    case Map.get(opts, key, Map.get(opts, Atom.to_string(key))) do
      "" -> nil
      v -> v
    end
  end

  # `:carry` (today's rule) | `{:override, lifecycle, param}` | `{:error, msg}`.
  defp shape_override(opts) do
    case opt(opts, :lifecycle) do
      nil ->
        :carry

      lifecycle when is_binary(lifecycle) ->
        param = opt(opts, :lifecycle_param)
        param = if is_binary(param) or is_nil(param), do: param, else: to_string(param)
        cs = Build.lifecycle_changeset(%Build{}, %{lifecycle: lifecycle, lifecycle_param: param})

        if cs.valid? do
          {:override, lifecycle, param}
        else
          {:error, "That isn't a time shape this event can take."}
        end

      _ ->
        {:error, "That isn't a time shape this event can take."}
    end
  end

  # ── who comes along ────────────────────────────────────────────────────────

  @doc """
  What each "who comes along" answer means on THIS event, counted:
  `%{"came" => %{"count", "unreachable", "available", "rule"}, "yes" => …,
  "none" => …}`.

  `count` is the people who would actually get an invitation — somebody the
  platform has no address for cannot be invited, and a number that includes
  them is a promise the copy cannot keep. `unreachable` says how many were
  left out for that. `rule` is the sentence the choice shows, so the words
  and the count come from the same place (the same argument as
  `delete_warning/1`).

  WHO CAME is the platform's own record, not a new one: the going and maybe
  answers (`Autogenesis.Attendance`, which the memory and the round history
  already read), the guest list on an event added after it happened, and the
  last finished round on a series. Check-in only ever ADDS to it (UX-AUDIT-6):
  somebody the host checked in at the door came whatever they answered, and a
  going answer nobody scanned still came – so the sentence names the door only
  when the door added somebody. An event that has not happened yet has nobody
  who came, and says so.

  Always excludes the host and anyone no longer on the event.
  """
  def people_options(%Build{} = source) do
    came = came_keys(source)
    yes = yes_keys(source)
    {waiting, waiting_missing} = waitlist_contacts(source)

    %{
      "came" => option(source, came, came_rule(source)),
      # WALKS-37-40-PLAN §4: a shop's own answer, offered only on a page that
      # takes orders – the sheet shows it in place of "who came".
      "ordered" =>
        if(shop?(source),
          do: option(source, ordered_keys(source), {true, "Everyone who placed an order."}),
          else: %{"count" => 0, "unreachable" => 0, "available" => false, "rule" => ""}
        ),
      "yes" => option(source, yes, {true, "Everyone whose answer here is going right now."}),
      "none" => %{"count" => 0, "unreachable" => 0, "available" => true, "rule" => "Just you – invite people once it's set up."},
      # UX-AUDIT-6 H1: the keenest people this event had, and the only ones
      # Mimi's own words ever promised a "next one". An ADDITION to whichever
      # answer is picked, not a fourth answer.
      "waitlist" => %{
        "count" => length(waiting),
        "unreachable" => waiting_missing,
        "available" => waiting != [],
        "rule" => "Everyone still waiting for a spot."
      },
      # What the copy keeps and what starts fresh, so the sheet promises
      # exactly what `do_fork` does.
      "carries" => carries(source),
      # The host's choice for a shop whose stock knows what it started with:
      # start full again (the default) or keep what was left.
      "restock" => %{"available" => restockable?(source)},
      # An auction's choice: bring the unsold lots (the default) or start
      # with none. Offered while any lot is unsold.
      "lots" => lots_option(source)
    }
  rescue
    _ ->
      %{
        "came" => %{"count" => 0, "unreachable" => 0, "available" => false, "rule" => ""},
        "yes" => %{"count" => 0, "unreachable" => 0, "available" => false, "rule" => ""},
        "none" => %{"count" => 0, "unreachable" => 0, "available" => true, "rule" => ""},
        "waitlist" => %{"count" => 0, "unreachable" => 0, "available" => false, "rule" => ""}
      }
  end

  def people_options(_), do: %{}

  defp lots_option(%Build{} = source) do
    with {:ok, %{} = ast} <- Jason.decode(source.raw_code || "") do
      live = Sandbox.Store.get_raw(source.id, "app_state", nil) || %{}
      n = Autogenesis.Lots.unsold_count(ast, live)
      %{"available" => n > 0, "count" => n}
    else
      _ -> %{"available" => false, "count" => 0}
    end
  rescue
    _ -> %{"available" => false, "count" => 0}
  end

  # A thing for sale that remembers what it started with (`qty_start`), so
  # "start full again" means something.
  defp restockable?(%Build{} = source) do
    with {:ok, %{} = ast} <- Jason.decode(source.raw_code || ""),
         [_ | _] = specs <- Autogenesis.Stock.specs(ast) do
      live = Sandbox.Store.get_raw(source.id, "app_state", nil) || %{}

      Enum.any?(specs, fn spec ->
        live |> Map.get(spec.source, []) |> List.wrap() |> Enum.any?(&(is_map(&1) and not is_nil(Map.get(&1, "qty_start"))))
      end)
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  @doc """
  The addresses of everybody still in this event's line: `{emails, missing}`.
  A row names its person by `customer_token` (a link guest's token or an
  account id) and may carry the email it was left with; the owner, and anyone
  since let in or banned, are not in line.
  """
  def waitlist_contacts(%Build{} = source) do
    ast =
      case Jason.decode(source.raw_code || "") do
        {:ok, %{} = a} -> a
        _ -> %{}
      end

    case Autogenesis.Rsvps.waitlist_collection(ast) do
      nil ->
        {[], 0}

      coll ->
        going = MapSet.new(Autogenesis.Rsvps.member_keys(source.id, "going"), &to_string/1)
        owner = to_string(source.owner_id)

        rows =
          source.id
          |> Autogenesis.Rsvps.waitlist_rows(coll)
          |> Enum.map(fn r -> {to_string(r["customer_token"] || r["created_by"] || ""), r["email"]} end)
          |> Enum.reject(fn {k, _} -> k == owner or MapSet.member?(going, k) end)
          |> Enum.reject(fn {k, _} -> k != "" and Autogenesis.EventBans.banned?(source.id, key_term(k)) end)

        {by_key, by_row} = Enum.split_with(rows, fn {k, _} -> k != "" end)
        {known, missing} = contacts(source, by_key |> Enum.map(&elem(&1, 0)) |> Enum.uniq())

        # A row whose person could not be resolved may still carry the address
        # it was left with.
        loose =
          (by_row ++ Enum.filter(by_key, fn {_, e} -> is_binary(e) end))
          |> Enum.map(&elem(&1, 1))
          |> Enum.filter(&(is_binary(&1) and String.contains?(&1, "@")))

        emails = (known ++ loose) |> Enum.uniq_by(&String.downcase/1)
        {emails, max(missing - length(loose), 0)}
    end
  rescue
    _ -> {[], 0}
  end

  defp key_term(k) do
    case Integer.parse(k) do
      {id, ""} -> id
      _ -> k
    end
  end

  defp option(source, keys, {available?, rule}) do
    {reachable, unreachable} = contacts(source, keys)

    %{
      "count" => length(reachable),
      "unreachable" => unreachable,
      "available" => available?,
      "rule" => rule
    }
  end

  defp came_rule(source) do
    cond do
      Autogenesis.Attendance.retro?(source) ->
        {true, "Everyone on the guest list, except anyone marked as not there."}

      source.lifecycle == "recurring" and last_round_rows(source) != nil ->
        door? = last_round_arrivals(source) != []
        {true, "Everyone who answered going or maybe for the last round#{if door?, do: ", and anyone checked in at the door", else: ""}."}

      # The door was kept, so it is who came (`Attendance.door_kept?/1`).
      PagePhase.past?(source) and Autogenesis.Attendance.door_kept?(source.id) ->
        {true, "Everyone checked in at the door."}

      PagePhase.past?(source) ->
        door? = Autogenesis.CheckIns.used?(source.id)
        {true, "Everyone who answered going or maybe#{if door?, do: ", and anyone checked in at the door", else: ""}."}

      true ->
        {false, "Nobody yet – this event hasn't happened."}
    end
  end

  # The last finished round's arrivals with a key (walk-ins have none), [] when
  # that round never used the door.
  defp last_round_arrivals(source) do
    case Autogenesis.Epochs.list_snapshots(source.id) do
      [%{"date" => date} | _] ->
        (Autogenesis.CheckIns.round_snapshot(source.id, date) || [])
        |> Enum.map(& &1["member_key"])
        |> Enum.reject(&is_nil/1)

      _ ->
        []
    end
  rescue
    _ -> []
  end

  @doc false
  # The member keys of the people who came, per the rule above.
  def came_keys(%Build{} = source) do
    raw =
      cond do
        Autogenesis.Attendance.retro?(source) ->
          Autogenesis.Attendance.keys(source)

        source.lifecycle == "recurring" and last_round_rows(source) != nil ->
          source
          |> last_round_rows()
          # A declined or still-pending answer was never admitted. Rounds
          # archived before the snapshot kept `approval` have no key and count
          # as they always did.
          |> Enum.filter(
            &(is_map(&1) and &1["status"] in ["going", "maybe"] and &1["approval"] not in ["declined", "pending"])
          )
          |> Enum.map(& &1["member_key"])
          # Check-in only adds: the round's arrivals came too.
          |> Kernel.++(last_round_arrivals(source))

        PagePhase.past?(source) ->
          Autogenesis.Attendance.keys(source)

        true ->
          []
      end

    on_the_event(source, raw)
  end

  @doc false
  # The buyers, still on the event (`Orders.buyer_keys/1`).
  def ordered_keys(%Build{} = source), do: on_the_event(source, Autogenesis.Orders.buyer_keys(source))

  defp shop?(source) do
    case Jason.decode(source.raw_code || "") do
      {:ok, %{} = ast} -> Autogenesis.Orders.shop?(ast)
      _ -> false
    end
  end

  @doc false
  def yes_keys(%Build{} = source),
    do: on_the_event(source, Autogenesis.Rsvps.member_keys(source.id, "going"))

  # The newest archived round's answers, or nil when the series has none.
  defp last_round_rows(source) do
    case Autogenesis.Epochs.list_snapshots(source.id) do
      [%{"date" => date} | _] ->
        case Sandbox.Store.get_raw(source.id, "epoch:rsvps:#{date}", %{}) do
          %{"rows" => rows} when is_list(rows) -> rows
          _ -> nil
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  # Not the host, and still on the guest list: somebody who left or was taken
  # off is not carried to the next one, whatever they answered.
  defp on_the_event(source, keys) do
    # UX-AUDIT-6 M1: plus-ones and walk-ins with their own record are on the
    # event without being on the roster – they come along too.
    roster =
      (Autogenesis.Rsvps.roster_keys(source.id) ++ Autogenesis.Companions.tokens(source.id))
      |> MapSet.new(&to_string/1)
    owner = to_string(source.owner_id)

    keys
    |> Enum.map(&to_string/1)
    |> Enum.uniq()
    |> Enum.reject(&(&1 == owner))
    |> Enum.filter(&MapSet.member?(roster, &1))
  end

  # Member keys → invitable addresses. An account is its account; a named guest
  # is the address they gave, unless they asked not to be emailed. Returns
  # `{emails, unreachable_count}`.
  defp contacts(source, keys) do
    guests =
      source.id
      |> Autogenesis.Participants.list_joined()
      |> Map.new(&{&1.token, &1})

    {emails, missing} =
      Enum.reduce(keys, {[], 0}, fn key, {acc, no} ->
        email =
          case Integer.parse(key) do
            {id, ""} ->
              case Autogenesis.Accounts.get_user(id) do
                %{email: e} when is_binary(e) and e != "" -> e
                _ -> nil
              end

            _ ->
              case Map.get(guests, key) do
                %{email: e, email_opt_out: out} when is_binary(e) and e != "" and out != true -> e
                _ -> nil
              end
          end

        if email, do: {[email | acc], no}, else: {acc, no + 1}
      end)

    {emails |> Enum.reverse() |> Enum.uniq_by(&String.downcase/1), missing}
  end

  @pending_key "fork:pending_invites"

  defp invite_people(_source, _new_build, _user_id, "none", false, _asked), do: %{invited: 0, skipped: 0, waiting: 0}

  # NOBODY IS INVITED TO A COPY WITH NO DAY (owner, Oct 2 2026; walk Journeys
  # 14 and 15). Making the copy used to email last year's guests at once –
  # "Jess invited you to Friendsgiving · 3–9 PM" with Going / Maybe / Can't,
  # a time with no day, for a dinner not planned yet. The people the host
  # picked are kept with the copy and invited the moment it has a date
  # (`release_invites/1`, from the one writer of a date); a copy that already
  # has one (a series keeps its rhythm) invites now.
  defp invite_people(source, new_build, user_id, people, waitlist?, asked) do
    {emails, missing} = invite_list(source, people, waitlist?, asked)

    cond do
      Autogenesis.Occurrence.next(new_build) ->
        send_invites(new_build, user_id, emails, missing)

      emails == [] ->
        %{invited: 0, skipped: missing, waiting: 0}

      true ->
        Sandbox.Store.put_quiet(new_build.id, @pending_key, %{"emails" => emails, "user_id" => user_id})
        %{invited: 0, skipped: missing, waiting: length(emails)}
    end
  end

  @doc """
  The invitations a copy has been holding until it had a day: sent now, once,
  if `build` has a date. Called from `Sandbox.set_lifecycle/4` after every
  write, so every door that dates the copy sends them.
  """
  def release_invites(%{id: id} = build) when is_integer(id) do
    with %{"emails" => [_ | _] = emails, "user_id" => user_id} <- Sandbox.Store.get_raw(id, @pending_key, nil),
         %Date{} <- Autogenesis.Occurrence.next(build) do
      # Cleared FIRST: a retry or a second date change never sends twice.
      Sandbox.Store.put_quiet(id, @pending_key, %{})
      %{invited: sent} = send_invites(build, user_id, emails, 0)

      Autogenesis.Funnel.track("copy_invites_released", %{build_id: id, user_id: user_id, props: %{"invited" => sent, "held" => length(emails)}})
      sent
    else
      _ -> 0
    end
  rescue
    _ -> 0
  end

  def release_invites(_), do: 0

  @doc "How many people a copy is holding invitations for until it has a day."
  def held_invites(build_id) when is_integer(build_id) do
    case Sandbox.Store.get_raw(build_id, @pending_key, nil) do
      %{"emails" => list} when is_list(list) -> length(list)
      _ -> 0
    end
  rescue
    _ -> 0
  end

  # The addresses "who comes along" means on this event: `{emails, missing}`.
  defp invite_list(source, people, waitlist?, asked) do
    {emails, missing} =
      case people do
        "came" -> contacts(source, came_keys(source))
        "yes" -> contacts(source, yes_keys(source))
        "ordered" -> contacts(source, ordered_keys(source))
        _ -> {[], 0}
      end

    # UX-AUDIT-6 H1: and the people who waited, when the host brings them.
    {emails, missing} =
      if waitlist? do
        {waiting, w_missing} = waitlist_contacts(source)
        {Enum.uniq_by(emails ++ waiting, &String.downcase/1), missing + w_missing}
      else
        {emails, missing}
      end

    # The co-hosts were already asked, as co-hosts.
    {Enum.reject(emails, &(String.downcase(&1) in asked)), missing}
  end

  defp send_invites(new_build, user_id, emails, missing) do
    if Autogenesis.Invites.may_invite?(new_build, user_id) do
      {take, over} = Enum.split(emails, @carry_cap)

      {sent, refused} =
        Enum.reduce(take, {0, 0}, fn email, {ok, no} ->
          case safe_send(new_build.id, user_id, email) do
            {:ok, _} -> {ok + 1, no}
            _ -> {ok, no + 1}
          end
        end)

      %{invited: sent, skipped: refused + missing + length(over), waiting: 0}
    else
      %{invited: 0, skipped: length(emails) + missing, waiting: 0}
    end
  end

  # THE WORDS THE HOST WROTE COME ALONG (owner, Oct 2 2026; walk Journey 15).
  # The copy kept the layout, the photo and the theme, but every word the
  # restaurant had typed came back as the template's – "Launch Night", "New
  # band · Write something here", an empty schedule – because those words live
  # in the event's STATE and the copy started from the seed. What the host
  # wrote (`Epochs.host_written/1`: inline words, the schedule, the lists people
  # take things from, and every `_c` text edited in place) comes across; what
  # guests did – answers, claims, votes, check-ins – does not.
  defp carry_words(source, new_build, {stock, lots}) do
    with {:ok, %{} = ast} <- Jason.decode(source.raw_code || "") do
      # An auction's unsold lots, when the host brings them (`Lots`).
      lot_keys = if lots == "unsold", do: Enum.map(Autogenesis.Lots.specs(ast), & &1.source), else: []
      keys = Enum.uniq(Autogenesis.Epochs.host_written(ast) ++ lot_keys)
      live = Sandbox.Store.get_raw(source.id, "app_state", nil) || %{}
      # Every list kept as database rows: declared, or loaded by the page's own
      # query (F67, Journey 77 – a kit with no schema read as state alone).
      queried =
        for {_id, %{"type" => "collection_query", "collection" => c}} <- Map.get(ast, "actions") || %{},
            is_binary(c),
            into: %{},
            do: {c, true}

      as_map = fn v -> if is_map(v), do: v, else: %{} end
      colls = queried |> Map.merge(as_map.(ast["collections"])) |> Map.merge(as_map.(ast["schemas"]))

      words =
        live
        |> Enum.filter(fn {k, _} -> is_binary(k) and (k in keys or String.starts_with?(k, "_c")) and not Map.has_key?(colls, k) end)
        |> Map.new()
        |> restock(ast, stock)
        |> release(ast)
        |> plan_progress_reset(ast)
        |> then(&if(lots == "unsold", do: Autogenesis.Lots.carry_unsold(&1, ast), else: &1))

      if map_size(words) > 0 do
        Autogenesis.Builds.StateServer.update(new_build.id, fn stored ->
          base = if map_size(stored) > 0, do: stored, else: Map.get(ast, "state") || %{}
          ns = Map.merge(base, words)
          {ns, ns}
        end)
      end

      # A host-written list kept as database rows (a schedule or a claim list
      # in a collection) comes across row by row.
      #
      # F89 (Journey 67): released like the state-kept ones. A trip's packing
      # list lives in a collection, and its copy said "3 of 3 claimed" with
      # the old packers' names on an event nobody had joined.
      keys
      |> Enum.filter(&Map.has_key?(colls, &1))
      |> Enum.each(fn name ->
        rows = Autogenesis.Collections.list(source.id, name)
        rows = release(%{name => rows}, ast) |> Map.fetch!(name)
        if rows != [], do: Autogenesis.Collections.replace_all(new_build.id, name, rows)
      end)
    end

    :ok
  rescue
    _ -> :ok
  end

  # A PLAN LIST'S PROGRESS STARTS AGAIN (F67, Journey 71): the songbook
  # comes across, each song back at what the page's own add writes ("Learning")
  # – how ready it was is this group's, this season's.
  defp plan_progress_reset(words, ast) do
    Enum.reduce(Autogenesis.Epochs.plan_list_progress(ast), words, fn {key, fields}, acc ->
      case Map.get(acc, key) do
        [_ | _] = rows ->
          Map.put(acc, key, Enum.map(rows, fn
            %{} = r ->
              Enum.reduce(fields, r, fn
                {f, nil}, row -> Map.delete(row, f)
                {f, v}, row -> Map.put(row, f, v)
              end)

            r ->
              r
          end))

        _ ->
          acc
      end
    end)
  end

  # A SHOP COMES BACK FULL: the treats carry, each back at what it started
  # with – a copy of a sold-out table is a table with nothing to sell. A
  # menu's dishes come back on: what was 86'd ran out that night, not for
  # good (walk Oct 10 2026, F23). The specials stay as the cook starred them.
  defp restock(words, ast, stock) do
    # Start full again: each item back at what it started with. Keep what's
    # left: what is left IS what this sale starts with, so its baseline moves
    # too – F82 (Journey 64): the copy kept the old `qty_start`, and its
    # Sales tab said "1 sold so far" with no orders at all.
    words =
      Enum.reduce(Autogenesis.Stock.specs(ast), words, fn spec, acc ->
        case Map.get(acc, spec.source) do
          [_ | _] = rows ->
            fresh = if stock == "left", do: &rebase(&1, spec.field), else: &refill(&1, spec.field)
            Map.put(acc, spec.source, Enum.map(rows, fresh))

          _ ->
            acc
        end
      end)

    Enum.reduce(Autogenesis.Stock.price_lists(ast), words, fn key, acc ->
      case Map.get(acc, key) do
        [_ | _] = rows -> Map.put(acc, key, Enum.map(rows, &back_on/1))
        _ -> acc
      end
    end)
  end

  # WHAT GUESTS TOOK DOES NOT CARRY. A list people take things from where
  # the taker is written on the row itself (a bring list, a slot board) comes
  # across with its items and nobody on them: the holder and its identity
  # field cleared, and a board's slots open again (MANUAL-LIFECYCLE-AUDIT
  # F35). A list whose takers live in their own list (`via`) never carries
  # that list in the first place.
  #
  # A row can mirror its holder in a flag of its own ("claimed": true beside
  # "claimed_by"). The page's own un-claim says what a free row looks like –
  # the write that empties the holder – so its literal values are put back
  # too (F89: the copy's packing list counted every item claimed).
  defp release(words, ast) do
    Enum.reduce(Autogenesis.Claims.specs(ast), words, fn
      %{holder: holder} = spec, acc when is_binary(holder) ->
        case Map.get(acc, spec.source) do
          [_ | _] = rows ->
            freed = unclaimed_values(ast, spec)
            Map.put(acc, spec.source, Enum.map(rows, &unheld(&1, spec, freed)))

          _ ->
            acc
        end

      _spec, acc ->
        acc
    end)
  end

  defp unheld(row, spec, freed) when is_map(row) do
    row = empty(row, spec.holder)
    row = if is_binary(spec[:holder_key]), do: empty(row, spec.holder_key), else: row
    row = Map.merge(row, Map.take(freed, Map.keys(row)))
    if spec[:board] == true and is_binary(spec[:available]), do: Map.put(row, spec.available, true), else: row
  end

  defp unheld(row, _spec, _freed), do: row

  # The literal values of the page's un-claim on this list: an update to the
  # source whose payload writes the holder empty. Only literals (never a
  # `$` path) and only flags beside the holder – the holder fields themselves
  # are emptied in their own shape above.
  defp unclaimed_values(ast, spec) do
    ast
    |> Map.get("actions", %{})
    |> collect_writes([])
    |> Enum.find_value(%{}, fn a ->
      payload = a["update_payload"]

      if (a["collection"] == spec.source or a["target"] == spec.source) and is_map(payload) and
           Map.get(payload, spec.holder) == "" do
        payload
        |> Enum.filter(fn {k, v} ->
          k not in [spec.holder, spec[:holder_key]] and (is_boolean(v) or is_number(v) or (is_binary(v) and not String.starts_with?(v, "$")))
        end)
        |> Map.new()
      end
    end)
  end

  defp collect_writes(%{"type" => t} = a, acc) when t in ["collection_update", "array_update"],
    do: [a | acc]

  defp collect_writes(%{} = m, acc), do: Enum.reduce(Map.values(m), acc, &collect_writes/2)
  defp collect_writes(l, acc) when is_list(l), do: Enum.reduce(l, acc, &collect_writes/2)
  defp collect_writes(_, acc), do: acc

  # A field emptied in its own shape: a row that holds several takers keeps
  # a list.
  defp empty(row, field) do
    case Map.get(row, field) do
      nil -> row
      l when is_list(l) -> Map.put(row, field, [])
      _ -> Map.put(row, field, "")
    end
  end

  defp back_on(%{"available" => false} = row), do: Map.put(row, "available", true)
  defp back_on(row), do: row

  defp refill(%{"qty_start" => start} = row, field) when is_binary(field) and not is_nil(start),
    do: Map.put(row, field, start)

  defp refill(row, _field), do: row

  defp rebase(%{"qty_start" => start} = row, field) when is_binary(field) and not is_nil(start),
    do: Map.put(row, "qty_start", Map.get(row, field, start))

  defp rebase(row, _field), do: row

  # One address that raises must not stop the rest, and must not undo a copy
  # that has already been made.
  defp safe_send(build_id, user_id, email) do
    Autogenesis.Invites.send(build_id, user_id, email)
  rescue
    _ -> {:error, :failed}
  end

  @doc """
  What starting this one over would destroy, counted: `%{photos, messages,
  guests}`. Zeroes for an event nobody has touched.

  Public because the REFUSAL below has to be able to say what is there — "this
  cannot be undone" is a warning, "12 people left 23 photos on it" is a fact.
  """
  def history(%Build{} = build) do
    %{
      photos: safely_count(fn -> Autogenesis.Memories.count(build) end),
      messages:
        safely_count(fn ->
          Repo.aggregate(from(m in Autogenesis.BuildMessages.Message, where: m.build_id == ^build.id), :count)
        end),
      guests:
        safely_count(fn ->
          Repo.aggregate(from(p in Autogenesis.Sandbox.Participant, where: p.build_id == ^build.id), :count)
        end)
    }
  end

  def history(_), do: %{photos: 0, messages: 0, guests: 0}

  @doc """
  WHAT DELETING THIS EVENT WOULD COST, in the four things somebody would want
  to have been told: the photos, the messages, the guests, and the number of
  people whose own memories it would leave.

  `history/1`'s three are things ON the event. `people` is the fourth because
  MEMORIES-PLAN §5 made a memory outlive membership: an event is now in the
  archive of everyone who was at it, and the owner's delete is the one act that
  still reaches all of them. A confirm that does not say so is not consent.
  """
  def toll(%Build{} = build) do
    build
    |> history()
    |> Map.put(:people, Autogenesis.Memberships.remembered_by_count(build.id))
    # "Is it somebody's memory yet", which since Sep 16 2026 includes a RUNNING
    # series with a closed round (MEMORIES-PLAN §5) — not `PagePhase.past?/2`,
    # which is "during" for as long as a series runs.
    |> Map.put(:past, Autogenesis.Memberships.memory?(build))
    # UX-AUDIT-3 H3: whether anybody but the host is on it – the one fact
    # that decides whether a delete deletes (`Removal.others?/2`, the same
    # test the delete itself runs) – and whether it is already called off.
    |> Map.put(:others, Autogenesis.Accounts.Removal.others?(build.id, build.owner_id))
    |> Map.put(:cancelled, not is_nil(build.cancelled_at))
  rescue
    _ -> %{photos: 0, messages: 0, guests: 0, people: 0, past: false, others: false, cancelled: false}
  end

  def toll(_), do: %{photos: 0, messages: 0, guests: 0, people: 0, past: false, others: false, cancelled: false}

  @doc """
  The sentence that confirm dialog should be showing, or nil when there is
  nothing worth naming and the generic warning is honest enough.

  Composed here rather than on the client for the same reason `reset_refusal`
  is: it is the platform's own voice, and a count assembled twice is a count
  that will one day disagree with itself.
  """
  def delete_warning(%Build{} = build), do: warning_for(toll(build))
  def delete_warning(_), do: nil

  @doc """
  The same sentence as a pure function of the toll, which is what makes it
  testable without a database behind it.
  """
  def warning_for(t) do
    # UX-AUDIT-3 H3: an event other people are on is not destroyed – it leaves
    # the host and stays for them (`Removal.let_go/2`) – so the warning says
    # what THEY will see rather than what is lost.
    cond do
      Map.get(t, :others, false) and not Map.get(t, :past, false) and not Map.get(t, :cancelled, false) ->
        "Everyone on it is told it's off, and their calendars update. " <>
          "Then it comes off your events – they keep the page, marked called off."

      Map.get(t, :others, false) ->
        case Map.get(t, :people, 0) do
          0 -> "It comes off your events. The people who were on it keep the page."
          1 -> "It comes off your events and memories. The one other person who was there keeps it, with their photos."
          n -> "It comes off your events and memories. The #{n} other people who were there keep it, with their photos."
        end

      true ->
        destroyed_warning(t)
    end
  rescue
    _ -> nil
  end

  defp destroyed_warning(t) do
    things =
      [
        {t.photos, "photo", "photos"},
        {t.messages, "message", "messages"},
        {t.guests, "guest", "guests"}
      ]
      |> Enum.filter(fn {n, _, _} -> n > 0 end)
      |> Enum.map(fn {n, one, many} -> "#{n} #{if n == 1, do: one, else: many}" end)
      |> sentence_list()

    # ONLY ONCE IT IS A MEMORY. Deleting an event that has not happened yet
    # also reaches everybody on it, but what they lose is a plan rather than a
    # night, and the guest count above already says how many. Calling a
    # forthcoming event somebody's memory would be the platform overclaiming.
    people =
      case {Map.get(t, :past, false), Map.get(t, :people, 0)} do
        {false, _} -> nil
        {_, 0} -> nil
        {_, 1} -> "takes it out of one other person's memories"
        {_, n} -> "takes it out of #{n} other people's memories"
      end

    case {things, people} do
      {nil, nil} ->
        nil

      {nil, p} ->
        "This deletes the page and " <> p <> ". It can't be undone."

      {th, nil} ->
        "This deletes " <> th <> ". It can't be undone."

      {th, p} ->
        "This deletes " <> th <> ", and " <> p <> ". It can't be undone."
    end
  rescue
    _ -> nil
  end

  defp sentence_list([]), do: nil
  defp sentence_list([one]), do: one
  defp sentence_list(parts) do
    {front, [last]} = Enum.split(parts, length(parts) - 1)
    Enum.join(front, ", ") <> " and " <> last
  end

  @doc "True when this event has already happened and other people left things on it."
  def has_history?(%Build{} = build) do
    # The same "is it a memory yet" as `toll/1`: a running series whose rounds
    # already closed carries other people's nights too (MEMORIES-PLAN §5, §9).
    if Autogenesis.Memberships.memory?(build) do
      h = history(build)
      h.photos > 0 or h.messages > 0 or h.guests > 0
    else
      false
    end
  rescue
    _ -> false
  end

  def has_history?(_), do: false

  @doc """
  Start this one over: same event, cleared. Owner-only at the channel; this
  function does the work and nothing else.

  REFUSED ON AN EVENT THAT HAS ALREADY HAPPENED AND CARRIES OTHER PEOPLE'S
  THINGS. Before the event, "the link is already out and I need to start
  clean" is exactly what this is for and it still does that. Afterwards the
  same tap deletes an archive that is not only the host's — the photos, the
  chat, and who was there — and `fork/3` gives them what they actually want
  in every case: a fresh copy, with the old one left as it was. Nothing is
  destroyed by refusing, which is the asymmetry that decides it.
  """
  def reset(%Build{} = build, user_id) when is_integer(user_id) do
    if has_history?(build) do
      {:error, {:has_history, history(build)}}
    else
      clear_data(build)
      clear_people(build, user_id)
      {:ok, Sandbox.get_build!(build.id)}
    end
  end

  def reset(_, _), do: {:error, "Authentication required"}

  defp safely_count(fun) do
    case fun.() do
      n when is_integer(n) -> n
      _ -> 0
    end
  rescue
    _ -> 0
  end

  # ── what carries ───────────────────────────────────────────────────────────

  # VISUAL-PLAN: the artwork carries. A fork is the same event again, so it
  # should look like it — and it cannot regenerate one, because MotifRunner is
  # enqueued from INTAKE and a fork never runs intake. Without this a copy would
  # be permanently plain, which is not a subtle degradation: the host would see
  # their event lose its identity by running it again.
  #
  # The held alternates come too, so "a different look" stays free on the copy.
  #
  # EVENT-IMAGE-PLAN: so do the host's own two choices about it. A host who set
  # their event loud, or typed a word onto the artwork, chose that for the
  # occasion rather than for one date — and the display string in particular is
  # theirs, so silently dropping it would be the copy quietly undoing their
  # work.
  # A PICTURE carries on its own too. It is the thing the host picked by hand,
  # and an event can have one with no generated motif at all — so this is keyed
  # on "is there anything to carry", not on the motif being present.
  defp carry_motif(source, new_build) do
    motif = Map.get(source, :motif)
    cover = Map.get(source, :cover_image)

    attrs =
      %{
        motif_variant: Map.get(source, :motif_variant),
        motif_display: Map.get(source, :motif_display),
        motif_display_style: Map.get(source, :motif_display_style),
        cover_image: cover,
        cover_height: Map.get(source, :cover_height),
        cover_focus: Map.get(source, :cover_focus),
        cover_credit: Map.get(source, :cover_credit),
        cover_ratio: Map.get(source, :cover_ratio),
        cover_tone: Map.get(source, :cover_tone)
      }
      |> then(fn a ->
        if is_map(motif),
          do: Map.merge(a, %{motif: motif, motif_options: Map.get(source, :motif_options) || []}),
          else: a
      end)

    if is_map(motif) or (is_binary(cover) and cover != "") do
      new_build
      |> Build.motif_changeset(attrs)
      |> Repo.update()
    end

    :ok
  rescue
    _ -> :ok
  end

  defp carry_details(source, new_build) do
    details =
      @carried
      |> Enum.reduce(%{}, fn field, acc ->
        case Map.get(source, field) do
          nil -> acc
          "" -> acc
          v -> Map.put(acc, Atom.to_string(field), v)
        end
      end)
      # More private, never more public: a memory kept private stays so.
      |> then(fn d -> if Map.get(source, :memory_public) == false, do: Map.put(d, "memory_public", false), else: d end)

    if details == %{} do
      :ok
    else
      case Sandbox.set_event_details(new_build.id, details) do
        {:ok, _} -> :ok
        :ok -> :ok
        _ -> :ok
      end
    end
  end

  # Who can get in. A new event is born on the link rung whatever it copies
  # (`Build`'s default), so an invite-only original is put back here – the
  # ladder only ever moves DOWN on a copy.
  # Any rung narrower than the link carries – invite-only AND the owner-only
  # "hidden" – so a copy is never more public than its original. Only "link"
  # (the birth default) needs no write.
  # The copy's last day when the host picked a new first day for a dated
  # event that ran several: the same number of days from the new start. nil
  # for every other shape, and for a source that ran one day.
  defp carried_span(source, "dated", param) when is_binary(param) do
    Autogenesis.Occurrence.carried_end(source, param)
  rescue
    _ -> nil
  end

  defp carried_span(_source, _lifecycle, _param), do: nil

  # TEAMS-PLAN §1: the domain door is narrower than the link too, and its
  # domain comes with it – the host already opened this event to it.
  defp carry_access(%Build{visibility: v} = source, new_build) when v in ["private", "domain", "hidden"] do
    new_build
    |> Build.visibility_changeset(%{visibility: v, door_domain: source.door_domain})
    |> Repo.update()

    :ok
  rescue
    _ -> :ok
  end

  defp carry_access(_source, _new_build), do: :ok

  defp carry_jobs(source, new_build) do
    Enum.each(@carried_store, fn key ->
      case Sandbox.Store.get_raw(source.id, key, nil) do
        %{} = row when map_size(row) > 0 -> Sandbox.Store.put_quiet(new_build.id, key, row)
        _ -> :ok
      end
    end)

    # Mimi checking what guests add keeps a column in step with its switch
    # (the photo gate reads it), so it is switched on through its own writer.
    if source.screening == true, do: Autogenesis.Screening.set_on(%{id: new_build.id}, true)

    :ok
  rescue
    _ -> :ok
  end

  # CO-HOSTS COME ALONG AS CO-HOST INVITATIONS – the platform's own "invite as
  # co-host" (`Invites.send/4` with `as_cohost`), which gives them the seat
  # back the moment they accept, and whose email says what they are being
  # asked. Sent whatever "who comes along" says: the people running it are not
  # guests. Returns the addresses asked, so the guest invitations leave them out.
  defp carry_cohosts(source, new_build, user_id) do
    # A team's organizers already hold their seats on a team copy.
    seated = if is_integer(new_build.team_id), do: Autogenesis.Teams.organizer_ids(new_build.team_id), else: []

    source.id
    |> Sandbox.cohost_user_ids()
    |> Enum.reject(&(&1 == user_id or &1 in seated))
    |> Enum.flat_map(fn id ->
      case Autogenesis.Accounts.get_user(id) do
        %{email: e} when is_binary(e) and e != "" ->
          Autogenesis.Invites.send(new_build.id, user_id, e, as_cohost: true)
          [String.downcase(e)]

        _ ->
          []
      end
    end)
  rescue
    _ -> []
  end

  @doc """
  WHAT COMES ALONG, in the words the Run it again sheet shows under its
  promise – computed from the source so the sheet cannot promise a setting
  this module does not carry. `%{"kept" => [line], "reset" => [line]}`.
  """
  def carries(%Build{} = source) do
    cohosts = source.id |> Sandbox.cohost_user_ids() |> length()
    handed? = match?(%{"act" => %{"on" => true}}, Sandbox.Store.get_raw(source.id, "manager", nil))

    kept =
      [
        "The page, its look and its details",
        source.visibility == "private" && "Invite-only",
        source.visibility == "domain" && Autogenesis.DomainDoor.label(source.door_domain),
        source.guest_list in ["hosts", "rsvp", "approval"] && "Who sees the guest list",
        source.guest_privacy in ["rsvp", "approval"] && "Who sees the address",
        (source.channel in ["virtual", "hybrid"] or is_binary(source.join_url)) && "Online, and its link",
        source.photo_approval == true && "Checking photos first",
        source.check_in == true && "Check-in at the door",
        Autogenesis.Payment.chip_in?(source) && "Chip-in",
        source.chat_closed == true && "The chat closed to posts",
        is_binary(source.arrival_note) and source.arrival_note != "" && "The arrival note",
        # The host's own words only – Mimi's for the event come along too,
        # but they are not something the host "rewrote".
        Autogenesis.Words.host_texts(source.id) != %{} && "The messages you rewrote",
        handed? && "The jobs you handed to Mimi",
        cohosts > 0 && "Your co-hosts, invited again (#{cohosts})"
      ]
      |> Enum.filter(&is_binary/1)

    reset =
      [
        "The date, the RSVP deadline and everyone's answers",
        source.share_with not in [nil, "", "none"] && "Showing it on your public page – you put it there when it's ready"
      ]
      |> Enum.filter(&is_binary/1)

    %{"kept" => kept, "reset" => reset}
  rescue
    _ -> %{"kept" => [], "reset" => []}
  end

  def carries(_), do: %{"kept" => [], "reset" => []}

  # ── what gets cleared ──────────────────────────────────────────────────────

  # The page's own rows: the synced state blob and every collection it
  # declares. The AST is untouched — the page keeps its shape, it just has
  # nothing in it, which is exactly what a fresh copy of it looks like.
  defp clear_data(build) do
    safely(fn -> Sandbox.Store.delete(build.id, "app_state") end)

    # The seed baseline describes the state we just destroyed. Left behind, the
    # next mount would reason about an event that no longer happened — it would
    # read the declaration as unchanged and keep a live value that is now the
    # freshly seeded one, which is harmless today and a trap the moment the
    # merge rules grow. Forget it with the state it describes.
    safely(fn -> Autogenesis.SeedBaseline.clear(build.id) end)

    build.raw_code
    |> declared_collections()
    |> Enum.each(fn name -> safely(fn -> Collections.replace_all(build.id, name, []) end) end)

    # FACTS-HANDOFF §1: and the platform's own leave-behind home, which no page
    # declares. Without this line "Start it over" emptied the state, the
    # collections, the RSVPs and the chat and left last time's photographs
    # standing — the one thing on the event that still said it had happened.
    # (The reset GUARD refuses outright on an event that has already happened
    # and carries other people's things, and `Reuse.history/1` counts these
    # through `Memories.count/1`, so this is the not-yet-happened case.)
    safely(fn -> Collections.replace_all(build.id, Autogenesis.Memories.platform_source(), []) end)

    # Round state and the round itself: a re-run starts at one.
    safely(fn -> Sandbox.Store.delete(build.id, "epoch") end)
    :ok
  end

  # The guest list, the answers and the conversation. The owner stays.
  defp clear_people(build, _owner_id) do
    safely(fn -> Repo.delete_all(from r in Autogenesis.Sandbox.Rsvp, where: r.build_id == ^build.id) end)
    # THIS HAS NEVER REMOVED A GUEST. It filtered on `m.user_id`, which the
    # Participant schema did not have until the identity work added it, so the
    # query failed and safely/1 swallowed it — every "start it over" left the
    # whole guest list in place while the copy said it had emptied it. The
    # owner is not a participant (a participant is account-less by definition;
    # the owner is `owner_id`), so there is nobody here to spare.
    safely(fn -> Repo.delete_all(from m in Autogenesis.Sandbox.Participant, where: m.build_id == ^build.id) end)
    safely(fn -> Repo.delete_all(from m in Autogenesis.BuildMessages.Message, where: m.build_id == ^build.id) end)
    :ok
  end

  defp declared_collections(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} ->
        names = Map.keys(Map.get(ast, "collections") || %{}) ++ Map.keys(Map.get(ast, "schemas") || %{})
        Enum.uniq(names)

      _ ->
        []
    end
  end

  defp declared_collections(_), do: []

  # A re-run must not half-happen because one table moved under us.
  defp safely(fun) do
    fun.()
    :ok
  rescue
    _ -> :ok
  end
end
