defmodule Autogenesis.PersonCard do
  @moduledoc """
  WHO IS THIS — one composition, two doors.

  Tapping somebody's name should show the same card wherever you tapped it:
  who they are, the handles they chose to publish, and the events of theirs
  they show people they know. What differs between an event page and a friends list is
  not the card, it is who is ALLOWED to open one — so the composition lives
  here and each door keeps its own gate.

  ## The two doors and the two gates

  ON AN EVENT (`build_channel`): you must be admitted to the guest list — if
  you cannot see who is coming there is nobody to tap — and the subject must
  be on that event's roster, so the handler cannot be used to probe arbitrary
  accounts.

  OFF AN EVENT (`user_channel`): there is no roster to be on, so the gate is
  the relationship itself — `known?/2`, which is `CapabilityPolicy`'s own
  `:circle` question asked about their name. That is deliberately the same
  test the projection below will apply facet by facet: a door that opened on
  one rule and drew on another would hand somebody an empty card and no
  reason for it.

  ## What it never does

  It takes no second opinion on visibility. `MemberProfile` is the single
  authorization path for another person's facets and every value here goes
  through it, so a handle that is not this viewer's to see comes back empty
  rather than being filtered afterwards by something that might disagree.

  A TOKEN GUEST resolves to a name and nothing else, by construction — there
  is no path from a token to an account. That is the sign-in incentive rather
  than a hole to paper over, and it is why `known?/2` refuses a token outright:
  a guest token belongs to one event and has no standing anywhere else.
  """

  alias Autogenesis.Accounts.MemberProfile
  alias Autogenesis.CapabilityPolicy
  alias Autogenesis.GuestPrivacy
  alias Autogenesis.Sandbox

  # Shared events drawn on the card, and how many shared events are scanned
  # for them, newest first. A relationship of years is still one card; the
  # count is of the most recent this many.
  @mutual_shown 6
  @mutual_scan 40

  @doc """
  The card. `viewer` is a viewer context (see `CapabilityPolicy.can_view?/3`)
  — a map carrying the viewer id and, on an event, the build id.

  THE VIEWER MUST BE A MAP WHEREVER A BUILD IS IN PLAY. A bare id has no build
  on it, so `:members` and the members half of `:circle` cannot resolve and
  every facet comes back empty — which is exactly what this card used to do.
  """
  def compose(viewer, key) do
    socials =
      viewer
      |> MemberProfile.project(key, :socials)
      |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)
      |> Map.new()

    name = MemberProfile.project(viewer, key, "name") || ""
    {viewer_id, subject_id} = {account(viewer), account(key)}
    between = relationship(viewer_id, subject_id)
    mutual = if name == "", do: [], else: mutual_events(viewer_id, subject_id)

    %{
      "member_key" => key,
      "name" => name,
      "avatar" => MemberProfile.project(viewer, key, "avatar") || "",
      "pronouns" => MemberProfile.project(viewer, key, "pronouns") || "",
      "socials" => socials,
      # The events they SHOW PEOPLE (link events with `share_with` friends or
      # friends of friends; the public rung is gone, ADDRESS-PLAN), and it
      # carries no records — a title, an icon, a date and a link. A token guest
      # has no account and therefore no events.
      "events" => events(key),
      # PUBLIC-MEMORIES-PLAN: the past events they keep on their profile – the
      # host's switch and their own, both asked on this read – less the ones
      # this viewer was at, which "events together" already draws. A token
      # guest has no account and therefore no memories; neither does a card
      # whose name MemberProfile withheld.
      "memories" => if(name == "", do: [], else: memories(subject_id, viewer_id)),
      # CARD 2 (Sep 17 2026): who they are TO YOU, and what you can do about
      # it. The handle rides the name – a card whose name MemberProfile
      # withheld does not name the account some other way – and goes to
      # accounts only: a link guest's card is a name.
      "handle" => if(name == "" or is_nil(viewer_id), do: "", else: handle(subject_id)),
      # PUBLIC-PAGE-PLAN: their public page, when they switched it on (Sep 27
      # 2026). Same gate as the handle.
      "page_url" => if(name == "" or is_nil(viewer_id), do: "", else: page_url(subject_id)),
      # PUBLIC-PAGE-PLAN part 2: the look the host gave their public page,
      # which their card wears off an event (on one, the event's own) – only
      # while the page is on; off, the card is the normal one. `%{}` is Mimi's
      # look. Same gate as the link.
      "look" => if(name == "" or is_nil(viewer_id), do: %{}, else: page_look(subject_id)),
      "relationship" => elem(between, 0),
      "request_id" => elem(between, 1),
      "can_message" => can_message?(viewer_id, subject_id),
      # PERSON-MUTE: whether this viewer muted them – the card's Mute/Unmute.
      "muted" => Autogenesis.PersonMutes.muted?(viewer_id, subject_id),
      "mutual_count" => length(mutual),
      "mutual_events" => Enum.take(mutual, @mutual_shown)
    }
  end

  @doc """
  MAY THIS VIEWER OPEN A CARD ON THIS PERSON, off an event.

  Asked as `CapabilityPolicy.can_view?/3` on the name rather than as a fourth
  copy of "friend or shared event": the `:circle` scope is where that rule
  lives, the card's own first line is the name, and asking the policy means
  the door can never admit somebody the card would then refuse to fill.
  """
  def known?(viewer_id, key) when is_integer(viewer_id) do
    case MemberProfile.normalize_member_id(to_string(key)) do
      id when is_integer(id) -> CapabilityPolicy.can_view?(viewer_id, id, "name")
      _ -> false
    end
  rescue
    _ -> false
  end

  def known?(_viewer_id, _key), do: false

  @doc """
  MAY THIS VIEWER OPEN A CARD ON THIS PERSON, on an event (Sep 17 2026).

  Being on the same roster used to be enough, and "on the roster" includes
  everybody who only took part through the link — so one vote through a
  forwarded link opened the name, avatar, pronouns and handles of everyone
  there, which `known?/2` had already stopped doing off the event. The event
  door now asks the same thing:

    * a HOST sees everyone on their own event (`host?`, the caller's gate);
    * yourself, always;
    * otherwise both are MEMBERS (invited, approved, a code, a host — never
      link-only) and the event's guest list lets the viewer see the subject
      there. That is `MemberProfile.contact_verdict/2`, the one standing rule
      the payment and contact doors already ask, not a fourth copy of it;
    * or they know each other anyway (`known?/2`: friends, or another event
      they were really at together).

  `:ok` or `{:refused, reason}` with the verdict's reason (`link_only`,
  `list_hidden`, `not_on_event`).
  """
  def event_verdict(build, viewer, key, host?) do
    cond do
      host? -> :ok
      to_string(viewer) == to_string(key) -> :ok
      true ->
        case MemberProfile.contact_verdict(%{caller_id: viewer, build_id: build.id}, key) do
          :ok -> :ok
          {:refused, reason} -> if known?(viewer, key), do: :ok, else: {:refused, reason}
        end
    end
  rescue
    _ -> {:refused, "not_on_event"}
  end

  # Per viewer, across both doors (Sep 17 2026). A person opens a handful of
  # cards; a sweep of every account on an event of hundreds does not get far.
  @card_limits [{30, 60}, {300, 86_400}]

  @doc "True while this viewer is inside the card budget. Counts the attempt."
  def within_rate?(viewer_key) when is_integer(viewer_key) or is_binary(viewer_key) do
    Autogenesis.SpamGuard.allow?({:person_card, to_string(viewer_key)}, @card_limits)
  rescue
    _ -> true
  end

  def within_rate?(_), do: false

  defp memories(subject_id, viewer_id) when is_integer(subject_id),
    do: Autogenesis.PublicMemories.profile(subject_id, viewer_id)

  defp memories(_subject_id, _viewer_id), do: []

  # In the host's own order (PUBLIC-PAGE-PLAN part 2): the events they pinned
  # to the top of their page first, then soonest first – the pins only while
  # the page is on (Sep 27 2026); off, soonest first.
  defp events(key) do
    case Integer.parse(to_string(key)) do
      {account_id, ""} ->
        settings = Autogenesis.PublicPages.get(account_id)

        account_id
        |> Sandbox.list_owner_upcoming_events()
        |> Autogenesis.PublicPages.order(if(settings["enabled"], do: settings, else: %{}))

      _ ->
        []
    end
  rescue
    _ -> []
  end

  @doc """
  `person_card_opened`, once per card a door hands out, and the card back so
  a channel can pipe through it. `door` is `"event"` (build channel) or
  `"account"` (user channel), the words `privileged_refused` already uses.
  """
  def track_opened(card, door, user_id, build_id) when is_map(card) do
    Autogenesis.Funnel.track("person_card_opened", %{
      user_id: user_id,
      build_id: build_id,
      props: %{
        "door" => door,
        "relationship" => card["relationship"],
        "can_message" => card["can_message"] == true,
        "mutual" => card["mutual_count"] || 0,
        "socials" => map_size(card["socials"] || %{}),
        "hosting" => length(card["events"] || []),
        "memories" => length(card["memories"] || [])
      }
    })

    card
  end

  # ── WHO THEY ARE TO YOU (Sep 17 2026) ────────────────────────────────────
  #
  # The owner: "message button prob shouldnt exist unless mutual community
  # members. mutual event history could also be interesting." And: can I add
  # somebody from their card? So the card now carries the relationship, the
  # one rule a direct message is sent by, and the events the two of you were
  # really at – each decided here, and nowhere on the device.

  @doc """
  WHERE THE TWO OF YOU STAND, as `{relationship, request_id}`.

    * `"self"` – your own card
    * `"community"` – an accepted connection (the product's word for friends)
    * `"requested"` – you asked; `request_id` is what `cancel_friend_request` takes
    * `"awaiting_you"` – they asked; `request_id` is what `respond_friend_request` takes
    * `"none"` – nothing yet, and a request is possible
    * `"blocked"` – YOU blocked them (unblock first, which the card does not offer)
    * `"unavailable"` – no request is possible: either side is not an account
      (a link guest has a token, never an account), or the subject is the
      platform's own steward

  A block THEY placed answers `"none"`, on purpose: `Social` refuses the
  request in the words it uses for nobody-by-that-name, so the card must not
  be the place that tells you they blocked you.
  """
  def relationship(viewer_id, subject_id)
      when is_integer(viewer_id) and is_integer(subject_id) and viewer_id == subject_id,
      do: {"self", nil}

  def relationship(viewer_id, subject_id) when is_integer(viewer_id) and is_integer(subject_id) do
    if steward?(subject_id) do
      {"unavailable", nil}
    else
      case Autogenesis.Social.relationship_status(viewer_id, subject_id) do
        {:accepted, _} -> {"community", nil}
        {:pending, id, :you_sent} -> {"requested", id}
        {:pending, id, :they_sent} -> {"awaiting_you", id}
        {:blocked, ^viewer_id} -> {"blocked", nil}
        {:blocked, _} -> {"none", nil}
        _ -> {"none", nil}
      end
    end
  rescue
    _ -> {"unavailable", nil}
  end

  def relationship(_viewer_id, _subject_id), do: {"unavailable", nil}

  @doc """
  MAY THE MESSAGE BUTTON EXIST – exactly the rule a direct message is sent
  by (`Messaging.can_message?/2`), so the card never offers a door the server
  then refuses.
  """
  def can_message?(viewer_id, subject_id), do: Autogenesis.Messaging.can_message?(viewer_id, subject_id)

  @doc """
  THE EVENTS YOU WERE BOTH AT, newest first – every one, uncapped by display
  (the card shows `#{@mutual_shown}` and the count), scanned over the
  `#{@mutual_scan}` most recently touched events the two share.

  An event counts only when ALL of this is true of it, and each clause is the
  platform's own answer rather than a copy:

    * both of you are on it, or were (the owner, a place on the list, or an
      `attendances` row for somebody released after it happened);
    * it HAPPENED (`Memberships.memory?/1`) – a thing you are both going to
      is not history, and a cancelled event is never one;
    * you were both THERE (`Attendance.keys/1` – the RSVP going/maybe, the
      guest list on a retro event, the arrivals when the host checked people
      in), a host of the event always counting as there;
    * the event's guest list lets YOU see them on it
      (`GuestPrivacy.list_allowed?/2`), or they host it. A hosts-only list
      hid everybody from everybody at the time, and this card is not a way
      around that afterwards.

  So an event the viewer was not at can never appear – the viewer's own
  standing is the first clause – and an account-less viewer (a link guest)
  or subject gets none of it.
  """
  def mutual_events(viewer_id, subject_id)
      when is_integer(viewer_id) and is_integer(subject_id) and viewer_id != subject_id do
    viewer_id
    |> shared_candidates(subject_id)
    |> Enum.filter(&together?(&1, viewer_id, subject_id))
    |> Enum.map(&event_tile/1)
    |> Enum.sort_by(&{&1["date"] || "", &1["id"]}, :desc)
  rescue
    _ -> []
  end

  def mutual_events(_viewer_id, _subject_id), do: []

  defp shared_candidates(a, b) do
    import Ecto.Query, only: [from: 2, subquery: 1]

    on_it = fn uid ->
      from(c in Autogenesis.Sandbox.Collaborator, where: c.user_id == ^uid, select: c.build_id)
    end

    was_on_it = fn uid ->
      from(t in Autogenesis.Sandbox.Attendance, where: t.user_id == ^uid, select: t.build_id)
    end

    from(bd in Autogenesis.Sandbox.Build,
      where: is_nil(bd.cancelled_at),
      where:
        bd.owner_id == ^a or bd.id in subquery(on_it.(a)) or bd.id in subquery(was_on_it.(a)),
      where:
        bd.owner_id == ^b or bd.id in subquery(on_it.(b)) or bd.id in subquery(was_on_it.(b)),
      order_by: [desc: bd.updated_at],
      limit: @mutual_scan
    )
    |> Autogenesis.Repo.all()
  end

  defp together?(build, viewer_id, subject_id) do
    subject_hosts? = GuestPrivacy.host?(build, subject_id)

    cond do
      not Autogenesis.Memberships.memory?(build) -> false
      not (subject_hosts? or GuestPrivacy.list_allowed?(build, viewer_id)) -> false
      true -> both_there?(build, viewer_id, subject_id, subject_hosts?)
    end
  rescue
    _ -> false
  end

  defp both_there?(build, viewer_id, subject_id, subject_hosts?) do
    there = MapSet.new(Autogenesis.Attendance.keys(build), &to_string/1)

    (GuestPrivacy.host?(build, viewer_id) or MapSet.member?(there, to_string(viewer_id))) and
      (subject_hosts? or MapSet.member?(there, to_string(subject_id)))
  end

  # A title, an icon, the day, and the host's own picture when it has one –
  # the column is already on the row, so the tile costs nothing to draw.
  defp event_tile(build) do
    # The day it happened, as the memory view itself says it.
    date =
      case Autogenesis.Occurrence.date_of(Autogenesis.Archive.memory_day(build)) do
        %Date{} = d -> Date.to_iso8601(d)
        _ -> nil
      end

    cover =
      case build.cover_image do
        "https://" <> _ = url -> url
        _ -> ""
      end

    %{
      "id" => build.id,
      "title" => build.title || "Untitled event",
      "icon" => build.icon || "",
      "date" => date,
      "cover" => cover
    }
  end

  # An account id from a viewer context (a map on an event, a bare id off
  # one) or a member key. A token stays a string, and a string is no account.
  defp account(%{} = viewer), do: account(viewer[:caller_id] || viewer["caller_id"])
  defp account(id) when is_integer(id), do: id

  defp account(key) when is_binary(key) do
    case MemberProfile.normalize_member_id(key) do
      id when is_integer(id) -> id
      _ -> nil
    end
  end

  defp account(_), do: nil

  defp handle(subject_id) when is_integer(subject_id) do
    case Autogenesis.Accounts.get_user(subject_id) do
      %{username: u} when is_binary(u) and u != "" -> u
      _ -> ""
    end
  rescue
    _ -> ""
  end

  defp handle(_), do: ""

  defp page_url(subject_id) when is_integer(subject_id) do
    case handle(subject_id) do
      "" -> ""
      h -> if Autogenesis.PublicPage.on?(subject_id), do: Autogenesis.Addresses.page_url(String.downcase(h)), else: ""
    end
  rescue
    _ -> ""
  end

  defp page_url(_), do: ""

  defp page_look(subject_id) when is_integer(subject_id) do
    if Autogenesis.PublicPage.on?(subject_id),
      do: Autogenesis.PublicPages.get(subject_id)["theme"] || %{},
      else: %{}
  rescue
    _ -> %{}
  end

  defp page_look(_), do: %{}

  defp steward?(subject_id) do
    case Autogenesis.Accounts.get_user(subject_id) do
      %Autogenesis.Accounts.User{} = u -> Autogenesis.Accounts.steward?(u)
      _ -> true
    end
  end
end
