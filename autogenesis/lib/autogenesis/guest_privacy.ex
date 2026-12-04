defmodule Autogenesis.GuestPrivacy do
  @moduledoc """
  Who sees the address and the who's-going list — the guest-privacy gate.

  Visibility (private / link / public) decides who can OPEN an event; it is
  entropy, not an auth wall, and it stays that way. This gate is the one
  thing on top of it: the street address and the guest list are the two
  facts a host may not want every link-holder to read. Three levels on the
  build (`guest_privacy`):

    * `open`     — anyone who can open the event sees both (the default);
    * `rsvp`     — after you answer (going or maybe) — a "no" needs neither;
    * `approval` — the host admits each answer first; until then the guest
                   sees "waiting for the host", holds no seat, and is listed
                   to hosts only.

  Hosts (owner / co-host) always see everything. The gate is applied in
  ONE place per payload — `gate_detail/3` on `build_detail`, `gate_rsvp/3`
  on the RSVP projection — so a new push site can't leak by forgetting it.
  The .ics (fetched by bearer token, no viewer) carries the venue NAME only
  when the event gates; the share copy never carried the street.

  ## OCCASION-PLAN §2 — TWO GATES, not one

  Those three levels used to answer for BOTH facts at once, so "show the
  address to everyone but keep the guest list to myself" was not sayable.
  There are now two predicates over two columns:

    * `address_allowed?/2` reads `guest_privacy` — the street, the
      coordinates, the .ics claim;
    * `list_allowed?/2` reads `guest_list` — who's coming, the roster, the
      waitlist, needs, transport, ask answers.

  `guest_list` is NULL on every event that existed before this, and NULL
  means FOLLOWS THE ADDRESS GATE (`list_level/1`). So nothing was
  backfilled and nothing changed behaviour; a host who wants them to differ
  says so, and only then do the two part company. Its fourth value `hosts`
  is the new capability: counts stay, names go, for everyone who is not a
  host.

  `allowed?/2` is kept as an alias of the ADDRESS gate. Every caller that
  meant the address goes on working unchanged; the two that meant the list
  were moved by hand.

  ## The time term

  `reveal_at` is an ISO8601 UTC instant. Before it, nobody but a host sees
  the street — whatever the level says, and whether or not they have
  answered. After it, the level applies normally. It gates the ADDRESS only.

  `list_reveal_at` is the guest list's own (owner, Sep 27 2026, reversing
  "a guest list that appears at six o'clock is a puzzle nobody asked for":
  "that should be there"). Before it, `list_level/1` answers `hosts` – the
  counts stay, the names go – and after it the host's rung applies.

  THE RULE THAT MAKES IT A FEATURE RATHER THAN A HOLE: the locked payload
  carries WHEN it opens, so the page can say "Location at 6:00pm" and count
  down. A gate that says nothing reads as broken; a gate that counts down is
  the entire point of a popup.
  """

  alias Autogenesis.{Rsvps, Sandbox}
  alias Autogenesis.Sandbox.Build
  import Ecto.Query, only: [from: 2]

  @doc """
  May this viewer (unified member key, or nil) see the ADDRESS?

  Kept under its old name as well (`allowed?/2`), because every caller that
  existed before the split meant this one.
  """
  def address_allowed?(%Build{} = build, viewer_key) do
    cond do
      # The time term comes FIRST and outranks everything but being a host:
      # before the reveal there is no level that admits anybody.
      not revealed?(build) -> host?(build, viewer_key)
      true -> at_level?(build, Map.get(build, :guest_privacy) || "open", viewer_key)
    end
  rescue
    _ -> false
  end

  def address_allowed?(_, _), do: true

  @doc """
  May this viewer see WHO IS COMING — the roster, the waitlist, needs,
  transport, ask answers, the past rounds' attendance?

  Reads `guest_list`, which is NULL on everything built before OCCASION-PLAN
  §2 and resolves to the address gate when it is.
  """
  def list_allowed?(%Build{} = build, viewer_key) do
    case list_level(build) do
      # The new rung. Not expressible through `at_level?` because no answer a
      # guest can give will ever satisfy it — that is what it means.
      "hosts" -> host?(build, viewer_key)
      level -> at_level?(build, level, viewer_key)
    end
  rescue
    _ -> false
  end

  def list_allowed?(_, _), do: true

  @doc """
  The list gate in force: the host's own choice, else the address gate.

  Resolved on READ rather than backfilled, so an event that never said
  anything about its guest list keeps behaving exactly as it did — and a
  host who later changes the address gate moves both, which is the reading
  that matches what they said.
  """
  def list_level(%Build{} = build) do
    cond do
      # THE LIST'S OWN REVEAL (owner, Sep 27 2026): until it passes the list
      # is the hosts' – counts stay, names go – whatever rung the host chose.
      # Resolved HERE so every reader of the list gate (the RSVP lists, the
      # roster, the chat's names, the tallies) holds it without being told.
      not list_revealed?(build) ->
        "hosts"

      true ->
        case Map.get(build, :guest_list) do
          l when is_binary(l) and l != "" -> l
          _ -> Map.get(build, :guest_privacy) || "open"
        end
    end
  end

  def list_level(_), do: "open"

  @doc """
  Has the address reveal passed? True whenever no reveal was declared, which
  is every event.
  """
  def revealed?(build, now \\ DateTime.utc_now()) do
    case reveal_at(build) do
      nil -> true
      at -> DateTime.compare(now, at) != :lt
    end
  end

  @doc """
  Has the GUEST LIST's reveal passed? True whenever none was declared.
  """
  def list_revealed?(build, now \\ DateTime.utc_now()) do
    case list_reveal_at(build) do
      nil -> true
      at -> DateTime.compare(now, at) != :lt
    end
  end

  @doc "The guest list's declared reveal instant as a DateTime, or nil."
  def list_reveal_at(build) when is_map(build), do: instant(Map.get(build, :list_reveal_at))
  def list_reveal_at(_), do: nil

  @doc "The declared reveal instant as a DateTime, or nil."
  def reveal_at(build) when is_map(build), do: instant(Map.get(build, :reveal_at))
  def reveal_at(_), do: nil

  defp instant(value) do
    case value do
      s when is_binary(s) and s != "" ->
        case DateTime.from_iso8601(s) do
          {:ok, dt, _} -> dt
          _ -> nil
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  @doc """
  UX-AUDIT M3: every member key the ADDRESS gate admits right now — `:all` on
  an open event past any reveal, else the set of answers that satisfy the
  level (hosts are not in it; every caller treats them separately).

  For a SEND that has to split one message by who may read the street — the
  day-before and day-of reminders. The same rungs `address_allowed?/2` walks
  one viewer at a time, in one read instead of one per recipient.
  """
  def address_keys(%Build{} = build) do
    level = Map.get(build, :guest_privacy) || "open"

    cond do
      not revealed?(build) ->
        MapSet.new()

      level == "open" ->
        :all

      true ->
        build.id
        |> Rsvps.list()
        |> Enum.filter(&allowed_by_rsvp?(level, &1))
        |> MapSet.new(&to_string(&1.member_key))
        |> MapSet.union(helping_keys(build, level))
    end
  rescue
    _ -> MapSet.new()
  end

  # WALKS-37-40-PLAN §3: taking something on is an answer – the marshal who
  # isn't running is told where the start line is. On the "rsvp" rung only:
  # "approval" waits for the host, who has not let them in.
  defp helping_keys(build, "rsvp"), do: Autogenesis.Helping.keys(build)
  defp helping_keys(_build, _level), do: MapSet.new()

  @doc "DEPRECATED name for `address_allowed?/2`. Kept: it is what every pre-split caller meant."
  def allowed?(build, viewer_key), do: address_allowed?(build, viewer_key)

  # The three rungs, shared by both gates.
  defp at_level?(build, level, viewer_key) do
    cond do
      level == "open" -> true
      is_nil(viewer_key) -> false
      # UX-AUDIT-6 M5: the host's "As a guest – after they say Going" preview
      # stands in as an answered, let-in guest, and never as a host.
      AutogenesisWeb.BuildChannel.Preview.going?(viewer_key) -> true
      AutogenesisWeb.BuildChannel.Preview.preview?(viewer_key) -> false
      host?(build, viewer_key) -> true
      true ->
        allowed_by_rsvp?(level, Rsvps.get(build.id, to_string(viewer_key))) or
          MapSet.member?(helping_keys(build, level), to_string(viewer_key))
    end
  end

  defp allowed_by_rsvp?("rsvp", %{status: s, approval: a}) when s in ~w(going maybe) and a in [nil, "approved"], do: true
  defp allowed_by_rsvp?("approval", %{approval: "approved"}), do: true
  defp allowed_by_rsvp?(_, _), do: false

  @doc "Is the event's gate the approval one?"
  def approval?(%Build{} = build), do: Map.get(build, :guest_privacy) == "approval"
  def approval?(_), do: false

  @doc """
  ASSISTANT-BLUEPRINT D6 (owner, Sep 21 2026): did a HOST – the owner or a
  co-host – invite this person by name? Then "let people in one by one" lets
  them straight in: the host already chose them. Everyone else still waits:
  whoever came by the link, and whoever a GUEST invited by name (a guest may
  invite unless the host said hosts only).

  An account: an invitation to them on this event from someone who hosts it
  now. A guest without an account: the invitation that made their row (email
  or text), when a host sent it – or that row, after they signed in with it.
  """
  def invited_by_host?(%Build{id: build_id} = build, member_key) when is_binary(member_key) or is_integer(member_key) do
    key = to_string(member_key)

    host? = fn uid -> is_integer(uid) and (uid == build.owner_id or Autogenesis.Sandbox.cohost?(build_id, uid)) end

    case Integer.parse(key) do
      {uid, ""} ->
        account_invited =
          Autogenesis.Repo.all(
            from(i in Autogenesis.Sandbox.Invite, where: i.build_id == ^build_id and i.receiver_id == ^uid, select: i.sender_id)
          )

        folded_in =
          Autogenesis.Repo.all(
            from(p in Autogenesis.Sandbox.Participant,
              where: p.build_id == ^build_id and p.user_id == ^uid and not is_nil(p.invited_by_id),
              select: p.invited_by_id
            )
          )

        Enum.any?(account_invited ++ folded_in, host?)

      _ ->
        case Autogenesis.Repo.get_by(Autogenesis.Sandbox.Participant, build_id: build_id, token: key) do
          %{invited_by_id: by} -> host?.(by)
          _ -> false
        end
    end
  rescue
    _ -> false
  end

  def invited_by_host?(_, _), do: false

  @doc """
  The build_detail a viewer may read: when the gate doesn't admit them the
  location keeps its NAME only and `details.locked` names the level, so the
  client can say "Address after you RSVP" instead of showing a hole.
  """
  def gate_detail(%{"details" => %{}} = detail, build, viewer_key) do
    gated = gate_detail_address(detail, build, viewer_key)

    gated =
      if is_integer(viewer_key) and viewer_key == Map.get(build, :owner_id) do
        case Autogenesis.GenerationFloor.next_revision(build) do
          nil -> Map.put(gated, "floor_sample", Autogenesis.GenerationFloor.sample?(build))
          revision -> Map.merge(gated, %{"floor_sample" => true, "floor_revision" => revision})
        end
      else
        gated
      end

    # A private event's calendar link is this viewer's own, whatever the
    # address gate said (the claim decides the street separately).
    if Map.get(build, :visibility) != "link",
      do: Map.put(gated, "ics_url", ics_url_for(build, viewer_key)),
      else: gated
  end

  def gate_detail(detail, _build, _viewer), do: detail

  defp gate_detail_address(%{"details" => %{} = details} = detail, build, viewer_key) do
    if address_allowed?(build, viewer_key) do
      # THE LINK IS NARROWED EVEN HERE. It rides this gate and then one more
      # rung of its own (VIRTUAL-PLAN §1, Autogenesis.Channel): an `open` event
      # hands every link-holder the street and still makes them answer before
      # it hands over the door key. An admitted viewer is not automatically an
      # answered one, so this branch cannot simply pass the payload through.
      detail = gate_link(detail, build, viewer_key)

      # An admitted viewer's calendar link carries the street.
      if Map.get(build, :guest_privacy) in [nil, "open"] or is_nil(detail["ics_url"]) do
        detail
      else
        Map.put(detail, "ics_url", ics_url_for(build, viewer_key))
      end
    else
      loc =
        case details["location"] do
          %{} = l -> %{"name" => l["name"] || l[:name]} |> Enum.reject(fn {_k, v} -> is_nil(v) end) |> Map.new()
          _ -> nil
        end

      # WHY it is locked, not just that it is. A pending reveal on an
      # otherwise `open` event would otherwise report "open" and read as a
      # bug; and the client needs to tell "answer to see it" from "wait to
      # see it", because only one of those is something the viewer can do.
      locked =
        if revealed?(build), do: Map.get(build, :guest_privacy) || "open", else: "reveal"

      details =
        details
        |> Map.put("location", loc)
        # The arrival note is the street's sibling, not a second question:
        # whoever may not read the address may not read how to get through
        # the door either. Blanked rather than dropped so the sheet can tell
        # "nothing typed" from "not yours to see" off `locked` alone.
        |> Map.put("arrival_note", nil)
        |> Map.put("locked", locked)
        |> Map.put("reveal_at", Map.get(build, :reveal_at))

      Map.put(detail, "details", gate_link_details(details, build, viewer_key))
    end
  end

  # The join link a viewer may read, and why not when they may not. Blanked
  # rather than dropped, for the same reason the arrival note is: the sheet has
  # to tell "nothing typed" from "not yours to see", and `join_locked` is what
  # says which.
  defp gate_link(%{"details" => %{} = details} = detail, build, viewer_key) do
    Map.put(detail, "details", gate_link_details(details, build, viewer_key))
  end

  defp gate_link(detail, _build, _viewer), do: detail

  defp gate_link_details(details, build, viewer_key) do
    details
    |> Map.put("join_url", Autogenesis.Channel.link_for(build, viewer_key))
    |> Map.put("join_locked", Autogenesis.Channel.link_locked(build, viewer_key))
  end

  @doc """
  The RSVP payload a viewer may read: hosts get everything (incl. the
  pending list); an admitted viewer gets the lists minus `pending`; a
  viewer the gate doesn't admit gets counts only and `lists_locked`.
  """
  def gate_rsvp(%{} = payload, build, viewer_key) do
    cond do
      host?(build, viewer_key) ->
        payload

      list_allowed?(build, viewer_key) ->
        payload
        |> Map.delete("pending")
        # UX-AUDIT-3 M7: who has paid is the host's alone.
        |> Map.delete("paid")
        |> hide_waitlist_rows()
        |> hide_needs_people()
        |> hide_transport_people()
        |> hide_cohort_people()
        |> hide_ask_answers()
        |> hide_guest_people()
        |> hide_day_people()
        |> hide_notes()
        |> hide_regulars()
        |> hide_moved_people()
        # UX-AUDIT-6 L2: who HASN'T answered is the host's chase list. A guest
        # keeps the count (arithmetic the page already shows) and never the
        # names – which a named headline used to put in front of every visitor
        # of a public event.
        |> Map.put("not_responded", [])

      true ->
        payload
        |> Map.delete("pending")
        |> Map.delete("paid")
        |> hide_waitlist_rows()
        |> hide_needs_people()
        |> hide_transport_people()
        |> hide_cohort_people()
        |> hide_ask_answers()
        |> hide_guest_people()
        |> hide_day_people()
        |> hide_regulars()
        |> hide_moved_people()
        |> Map.merge(%{"going" => [], "maybe" => [], "no" => [], "not_responded" => [], "lists_locked" => true})
        |> hide_item_lists()
    end
  end

  def gate_rsvp(other, _build, _viewer), do: other

  # UX-AUDIT-5 M2: who said yes before the day moved, and how many, is the
  # host's working list. A guest keeps the question and the new day (both on
  # the page anyway) and their own mark (`mine.before_move`).
  defp hide_moved_people(%{"moved" => %{} = m} = payload),
    do: Map.put(payload, "moved", Map.take(m, ["question", "day"]))

  defp hide_moved_people(payload), do: payload

  # Session attendance lists follow the event's lists: counts and the
  # viewer's own answer stay, names go.
  defp hide_item_lists(%{"items" => %{} = items} = payload) do
    Map.put(payload, "items", Map.new(items, fn {k, v} -> {k, Map.merge(v, %{"going" => [], "maybe" => [], "no" => []})} end))
  end

  defp hide_item_lists(payload), do: payload

  # UX-AUDIT-2 (second read): the RSVP note answers "Anything else the host
  # should know?" — an allergy, a wheelchair, a question. It rode every row of
  # the who's-going lists to every admitted device and only the client hid it,
  # which is privacy that holds on screen and nowhere else. The viewer's own
  # note stays in `mine`; everyone else's goes, in the event's lists and in
  # every session's.
  defp hide_notes(payload) do
    strip = fn rows when is_list(rows) -> Enum.map(rows, &drop_note/1); other -> other end
    strip_lists = fn m -> Enum.reduce(~w(going maybe no), m, fn k, acc -> if Map.has_key?(acc, k), do: Map.update!(acc, k, strip), else: acc end) end

    payload
    |> strip_lists.()
    |> case do
      %{"items" => %{} = items} = p -> Map.put(p, "items", Map.new(items, fn {k, v} -> {k, if(is_map(v), do: strip_lists.(v), else: v)} end))
      p -> p
    end
  end

  defp drop_note(%{} = row), do: Map.delete(row, "note")
  defp drop_note(row), do: row

  # UX-AUDIT-7 H3: who is a regular, and whose Going the platform wrote for
  # them, are host instruments. Being on "every week" is between the guest and
  # the host, and "we answered for this person because they have not been seen
  # in six weeks" is nobody else's business at all – it would read on a public
  # page as a list of who is drifting away.
  defp hide_regulars(payload) do
    strip = fn
      rows when is_list(rows) -> Enum.map(rows, &drop_regular/1)
      other -> other
    end

    ~w(going maybe no not_responded)
    |> Enum.reduce(payload, fn k, acc ->
      if Map.has_key?(acc, k), do: Map.update!(acc, k, strip), else: acc
    end)
    |> case do
      %{"items" => %{} = items} = p ->
        Map.put(p, "items", Map.new(items, fn {k, v} ->
          {k,
           if(is_map(v),
             do: Enum.reduce(~w(going maybe no), v, fn kk, acc -> if(Map.has_key?(acc, kk), do: Map.update!(acc, kk, strip), else: acc) end),
             else: v)}
        end))

      p ->
        p
    end
  end

  defp drop_regular(%{} = row), do: row |> Map.delete("regular") |> Map.delete("carried")
  defp drop_regular(row), do: row

  # A name next to a need is the host's alone (CARE-PLAN §1: mediated,
  # health-adjacent). Everyone else keeps the counts and their own.
  defp hide_needs_people(%{"needs" => %{} = n} = payload),
    do: Map.put(payload, "needs", Map.put(n, "people", []))

  defp hide_needs_people(payload), do: payload

  # Who needs a lift and who is driving is the host's list — the page keeps
  # the counts and the viewer keeps their own answer.
  defp hide_transport_people(%{"transport" => %{} = t} = payload),
    do: Map.put(payload, "transport", Map.put(t, "people", []))

  defp hide_transport_people(payload), do: payload

  # VIRTUAL-PLAN §M4: who is in the room and who is on the link is the host's
  # list, for the same reason the transport one is. The page keeps the split
  # (it is arithmetic over a headcount it already shows) and the viewer keeps
  # their own answer.
  defp hide_cohort_people(%{"cohort" => %{} = c} = payload),
    do: Map.put(payload, "cohort", Map.put(c, "people", []))

  defp hide_cohort_people(payload), do: payload

  # GUESTS §1: who is bringing whom, and who still owes a name, is the host's
  # working list. The NAMES themselves are not hidden here — they ride the
  # who's-going lists, and the gate above empties those for a viewer it does
  # not admit, so a plus-one is exactly as visible as the person bringing
  # them. What goes is the host's read of it, like needs and transport people.
  defp hide_guest_people(%{"guests" => %{} = g} = payload),
    do: Map.put(payload, "guests", Map.merge(g, %{"people" => [], "owing" => []}))

  defp hide_guest_people(payload), do: payload

  # MULTIDAY-PLAN §4: which days each guest is coming is the host's list. The
  # per-day COUNTS stay for everyone – the needs/transport precedent, not the
  # asks one: "12 on Sat 4" is arithmetic over the going headcount the page
  # already shows, and the platform, not the host, wrote the question. The
  # viewer keeps their own pick (`mine`).
  defp hide_day_people(%{"days" => %{} = d} = payload),
    do: Map.put(payload, "days", Map.put(d, "people", []))

  defp hide_day_people(payload), do: payload

  # ASKS-PLAN §1: an ask is whatever the host typed, so unlike needs and
  # transport — whose aggregates are safe on the page ("3 need a ride") — the
  # TALLY goes too, not just the names. A guest sees the questions and their
  # own answers; everything about everyone else is the host's.
  #
  # A PRIVATE host-set question (owner, Sep 30 2026 – "has this guest paid")
  # goes whole: its label and its line are the hosts' too, not just its answers.
  #
  # THE COUNTS THE HOST PUBLISHED stay (`show_tally`, as `Asks.published/1`):
  # the host asked the question and chose to show its numbers, so a guest
  # gets that question's tally – counts only, `tally/2` carries no name – and
  # the RSVP card draws it. Emptied with the rest, the switch did nothing on
  # an event made by hand (walk, Journey 34).
  defp hide_ask_answers(%{"asks" => %{} = a} = payload) do
    private = for %{"private" => true, "key" => k} <- a["questions"] || [], do: k
    lines = if is_map(a["lines"]), do: Map.drop(a["lines"], private), else: a["lines"]
    questions = Enum.reject(a["questions"] || [], &(&1["key"] in private))
    shown = for %{"show_tally" => true, "key" => k} = q <- questions, q["hidden"] != true, do: k
    tally = if is_map(a["tally"]), do: Map.take(a["tally"], shown), else: %{}

    Map.put(
      payload,
      "asks",
      Map.merge(a, %{"people" => [], "tally" => tally, "questions" => questions, "lines" => lines})
    )
  end

  defp hide_ask_answers(payload), do: payload

  # Who is waiting is the host's list; everyone else keeps the count and
  # their own place in it.
  defp hide_waitlist_rows(%{"waitlist" => %{} = w} = payload),
    do: Map.put(payload, "waitlist", Map.put(w, "rows", []))

  defp hide_waitlist_rows(payload), do: payload

  @doc """
  The roster a viewer may read (People sheet + `$members`): hosts and
  admitted viewers get everyone; a viewer the gate doesn't admit gets the
  hosts and themselves — enough to know who's running it, not who's coming.
  `key_of` extracts a member's unified key from a roster row.
  """
  def gate_roster(members, build, viewer_key, key_of) when is_list(members) do
    if list_allowed?(build, viewer_key) do
      members
    else
      keep = MapSet.new(host_keys(build) ++ [to_string(viewer_key || "")])
      Enum.filter(members, fn m -> MapSet.member?(keep, to_string(key_of.(m))) end)
    end
  end

  def gate_roster(other, _build, _viewer, _key_of), do: other

  @doc "Same gate for the `$members` directory (a map keyed by member id)."
  def gate_directory(%{} = dir, build, viewer_key) do
    if list_allowed?(build, viewer_key) do
      dir
    else
      keep = MapSet.new(host_keys(build) ++ [to_string(viewer_key || "")])
      Map.filter(dir, fn {k, _v} -> MapSet.member?(keep, to_string(k)) end)
    end
  end

  def gate_directory(other, _build, _viewer), do: other

  @doc """
  UX-AUDIT-2 M3 — THE CHAT FOLLOWS THE LIST GATE.

  "Only hosts see who's coming" was a promise the chat broke: anybody with the
  link could open it and read every message under its sender's name. For a
  surprise party or a support group that is the reason the host chose the
  setting. A viewer the LIST gate does not admit now reads the words under
  "A guest" – never the name, the username or the key that would reach a
  person card. Unchanged: their own messages, the hosts' (who are running it
  and are named on the page anyway), and Mimi's.

  `hosts` is the host key set when the caller already has it (a list render),
  so a page of fifty messages is one read, not fifty.
  """
  def gate_message(msg, build, viewer_key, hosts \\ nil)

  def gate_message(%{} = msg, %Build{} = build, viewer_key, hosts) do
    sender = to_string(msg_get(msg, :sender_key) || "")

    cond do
      list_allowed?(build, viewer_key) -> msg
      sender != "" and sender == to_string(viewer_key || "") -> msg
      sender == Autogenesis.BuildMessages.mimi_token() -> msg
      sender in (hosts || host_keys(build)) -> msg
      true -> anonymize_message(msg)
    end
  rescue
    _ -> anonymize_message(msg)
  end

  def gate_message(msg, _build, _viewer, _hosts), do: msg

  @doc "The host key set `gate_message/4` takes, read once for a list."
  def host_key_set(%Build{} = build), do: host_keys(build)
  def host_key_set(_), do: []

  defp anonymize_message(msg) do
    anon = %{id: nil, guest: true, anonymous: true, username: "A guest", signature_name: "A guest", signature_font: nil}

    msg
    |> msg_put(:user_id, nil)
    |> msg_put(:sender_key, "anonymous")
    |> msg_put(:sender, anon)
  end

  defp msg_get(msg, key), do: Map.get(msg, key) || Map.get(msg, to_string(key))

  defp msg_put(msg, key, value) do
    if Map.has_key?(msg, to_string(key)) and not Map.has_key?(msg, key),
      do: Map.put(msg, to_string(key), value),
      else: Map.put(msg, key, value)
  end

  defp host_keys(build) do
    [build.owner_id | Sandbox.cohost_user_ids(build.id)] |> Enum.reject(&is_nil/1) |> Enum.map(&to_string/1)
  rescue
    _ -> [to_string(build.owner_id)]
  end

  # ── the per-viewer calendar link ───────────────────────────────────────

  @ics_salt "event-ics-viewer"
  @ics_max_age 60 * 60 * 24 * 120

  @doc """
  The .ics URL for THIS viewer: on a gated event an admitted viewer gets a
  link carrying a signed (build, member) claim so the calendar entry can
  hold the street; everyone else gets the plain (name-only) link.
  """
  def ics_url_for(build, viewer_key) do
    base = AutogenesisWeb.ChannelSerializers.ics_base(build)
    signed = fn -> base <> "?v=" <> Phoenix.Token.sign(AutogenesisWeb.Endpoint, @ics_salt, {build.id, to_string(viewer_key)}) end

    cond do
      is_nil(base) -> nil
      # A private event has no link anyone may use, so the claim is what opens
      # the calendar at all – for somebody the event admits, and nobody else.
      # Whether it also carries the street is still `ics_claim_allows?/2`.
      Map.get(build, :visibility) != "link" -> if calendar_admitted?(build, viewer_key), do: signed.()
      Map.get(build, :guest_privacy) in [nil, "open"] -> base
      not address_allowed?(build, viewer_key) -> base
      true -> signed.()
    end
  rescue
    _ -> nil
  end

  @doc """
  Does a signed `v` claim open the calendar of an event with no public link?
  The claim's holder must still be somebody the event admits – a host, a
  member, a guest with a full identity – so a link forwarded after they were
  removed stops working.
  """
  def ics_claim_admits?(build, claim) do
    case ics_claim_key(build, claim) do
      nil -> false
      key -> calendar_admitted?(build, key)
    end
  end

  defp calendar_admitted?(build, key) do
    key = to_string(key || "")

    cond do
      key == "" ->
        false

      host?(build, key) ->
        true

      match?({_, ""}, Integer.parse(key)) ->
        {id, ""} = Integer.parse(key)
        Sandbox.admitted_member?(build, id)

      true ->
        Autogenesis.Participants.full?(build.id, key)
    end
  rescue
    _ -> false
  end

  @doc "Does a signed `v` claim admit its holder to the street on this build?"
  def ics_claim_allows?(build, claim) when is_binary(claim) do
    case Phoenix.Token.verify(AutogenesisWeb.Endpoint, @ics_salt, claim, max_age: @ics_max_age) do
      {:ok, {build_id, key}} when build_id == build.id -> address_allowed?(build, key)
      _ -> false
    end
  rescue
    _ -> false
  end

  def ics_claim_allows?(_, _), do: false

  @doc """
  The viewer key a signed `v` claim stands for, or nil.

  `ics_claim_allows?/2` answers the address question; the JOIN LINK asks a
  different one (it carries a floor of its own), so the caller needs the
  identity rather than a yes. Same token, same verification, one extra reader
  instead of a second signing scheme.
  """
  def ics_claim_key(build, claim) when is_binary(claim) do
    case Phoenix.Token.verify(AutogenesisWeb.Endpoint, @ics_salt, claim, max_age: @ics_max_age) do
      {:ok, {build_id, key}} when build_id == build.id -> key
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def ics_claim_key(_, _), do: nil

  @doc """
  Is this unified member key a host of the build?

  Public because `Autogenesis.Channel` asks the same question about the join
  link, and a second copy of the account-id-or-token mapping is exactly how two
  gates come to disagree about who a host is.
  """
  def host?(build, viewer_key) do
    case viewer_key do
      id when is_integer(id) -> Sandbox.host?(build, id)
      s when is_binary(s) ->
        case Integer.parse(s) do
          {id, ""} -> Sandbox.host?(build, id)
          _ -> false
        end

      _ -> false
    end
  rescue
    _ -> false
  end
end
