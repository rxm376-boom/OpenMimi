defmodule Autogenesis.PublicMemories do
  @moduledoc """
  MEMORIES ON PROFILES (PUBLIC-MEMORIES-PLAN, Sep 18 2026).

  A profile shows two things about a person's events: what they are hosting
  (`Sandbox.list_owner_upcoming_events/2`, unchanged) and, from this module,
  the past events they chose to keep on it. A public memory is a different
  thing from a public event, and it is decided by TWO switches owned by two
  different people.

  ## The host's switch

  `builds.memory_public`. NULL follows what the event already was – anyone
  with the link AND shown to friends or friends of friends
  (`default_public?/1`) – so every event arrives at the right answer without
  anybody touching it. true/false is the host's own call, in either
  direction: hide a public event's memory, or make a private past event a
  public one. Written only through `set_event_details` (Settings and Ask
  Mimi), never by Mimi's automatic verbs (`Manager` subtracts it): it puts
  who came on strangers' screens.

  ## Each person's switch

  A `profile_memories` row per person per event: `shown` on their profile or
  not (and `hidden` / `removed`, their own gallery – below). The candidates are
  exactly the person's memory gallery – every event they host, are on, or
  were released from after it happened – so there is no second definition of
  "your events" to drift from the first.

  What a profile shows is `listed?(build) and shown` – worked out on EVERY
  read and never copied. A host turning a memory private takes it off every
  guest's profile at once; nobody has to clean anything up. A guest can hide
  a public memory, and can never show a private one: the host's wish wins.

  ## Defaults, decided by what each person knew

    * a HOST shows their own public memory unless they hide it – they chose;
    * a GUEST shows it by default only if the event was ALREADY public when
      they went (`default_public?/1`). A host who makes it public afterwards
      does not put the guest's attendance on the guest's profile for them:
      it waits hidden until the guest adds it.

  ## What a stranger sees

  `public_view/1`: the face, the title, the day, how many came – never who –
  and the photos the album shows anybody who went. Every guest's are in it
  (owner, Sep 27 2026: a guest who did not want their photos seen would not
  have added them – the switch that held theirs back is gone). No likes, no
  cover pin, no door into the event.

  ## The address after the event

  Once an event has happened (`door_closed?/1`, asked by the join gate) its
  link FOLLOWS THE MEMORY for somebody who was not there: the public memory
  when the host let it be one, a calm line when they kept it private – never
  the PAGE, whose own gallery holds every guest's photos. People who were
  there – members, an account released after it, a guest who took part – are
  not strangers and are not affected. Somebody who went and never RSVP'd asks
  the host from that screen (`request_join`), and a yes makes them a member.

  AN EVENT ADDED AFTER IT HAPPENED (`retro`) keeps its link open: the host
  sends it precisely so the people who were there can add what they have,
  and it has no "during" in which they could have taken part first.

  The custom address goes back to everybody at the same moment
  (`sweep_ended/1`): a memory lives at its host's path, which never breaks.
  A released name keeps reaching its event for `@address_hold_days` days and
  nobody else may claim it meanwhile, so a link still in a group chat never
  opens somebody else's event the morning after.
  """

  import Ecto.Query

  require Logger

  alias Autogenesis.{GuestPrivacy, Memberships, Repo, Sandbox}
  alias Autogenesis.Sandbox.{Attendance, Build, Collaborator, ProfileMemory, ReleasedAddress}

  # How many memories a profile carries. A strip, not an archive: somebody
  # with years of events is still one card.
  @profile_max 24

  # How many of a person's events are scanned for the lists, newest first.
  @scan 400

  # How long a released custom address keeps reaching its old event before
  # anybody else may claim it (owner, Sep 18 2026: two weeks).
  @address_hold_days 14

  # A memory that became public at an end sweep is announced within this many
  # days of it; older events that were already over when this shipped are
  # not announced all at once.
  @announce_window_days 3

  # PUBLIC-PAGE-PLAN: `everyone` shows what `mutuals` shows, and more.
  @shown_to ~w(friends mutuals everyone)


  def address_hold_days, do: @address_hold_days

  # ── the host's switch ──────────────────────────────────────────────────────

  @doc "What the host's switch follows while they have never set it."
  def default_public?(%{} = build) do
    Map.get(build, :visibility) == "link" and Map.get(build, :share_with) in @shown_to
  end

  def default_public?(_), do: false

  @doc """
  The host's effective answer: may this event's memory be public? A hidden
  (owner-only) event never is, whatever the column says.
  """
  def public?(%{} = build) do
    cond do
      Map.get(build, :visibility) == "hidden" -> false
      Map.get(build, :memory_public) == true -> true
      Map.get(build, :memory_public) == false -> false
      true -> default_public?(build)
    end
  end

  def public?(_), do: false

  @doc "Public AND a memory yet – the only events a profile can carry."
  def listed?(%Build{} = build), do: public?(build) and Memberships.memory?(build)
  def listed?(_), do: false

  # ── who is on it ───────────────────────────────────────────────────────────

  @doc """
  Every account this event is in the memory gallery of: the owner, everyone
  on its list (any source, co-hosts included), and everyone released from it
  after it happened. The steward, who holds kept memories nobody hosts, is
  never anybody's.
  """
  def people_ids(build_id) when is_integer(build_id) do
    owner = from(b in Build, where: b.id == ^build_id, select: b.owner_id)
    on_it = from(c in Collaborator, where: c.build_id == ^build_id, select: c.user_id)
    was_on_it = from(a in Attendance, where: a.build_id == ^build_id, select: a.user_id)
    steward = Autogenesis.Accounts.steward_id()
    # UX-AUDIT-2 H4: somebody who said they were not coming did not have the
    # night. On a public profile, "was there" is a claim strangers read.
    declined = Autogenesis.Attendance.declined_keys(build_id)

    (Repo.all(owner) ++ Repo.all(on_it) ++ Repo.all(was_on_it))
    |> Enum.filter(&(is_integer(&1) and &1 != steward))
    |> Enum.reject(&MapSet.member?(declined, to_string(&1)))
    |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  def people_ids(_), do: MapSet.new()

  defp host?(build, user_id), do: GuestPrivacy.host?(build, user_id)

  @doc "A person's own default for one event, before they have said anything."
  def default_shown?(build, user_id) do
    host?(build, user_id) or default_public?(build)
  end

  @doc "Is this memory on this person's profile? `row` is theirs for it, or nil."
  def shown?(build, user_id, row \\ :read)

  def shown?(build, user_id, :read), do: shown?(build, user_id, row(user_id, Map.get(build, :id)))

  def shown?(build, user_id, row) do
    listed?(build) and own_choice(build, user_id, row)
  end

  defp own_choice(build, user_id, row) do
    case row do
      # Hidden from their own memories is off their profile too.
      %{hidden: true} -> false
      %{shown: s} when is_boolean(s) -> s
      _ -> default_shown?(build, user_id)
    end
  end

  @doc "The people who show this event's memory on their profile."
  def showers(%Build{} = build) do
    if listed?(build) do
      people = people_ids(build.id)
      rows = rows_for_build(build.id)
      Enum.filter(people, &own_choice(build, &1, Map.get(rows, &1)))
    else
      []
    end
  end

  def showers(_), do: []

  # ── rows ───────────────────────────────────────────────────────────────────

  def row(user_id, build_id) when is_integer(user_id) and is_integer(build_id) do
    Repo.get_by(ProfileMemory, user_id: user_id, build_id: build_id)
  rescue
    _ -> nil
  end

  def row(_, _), do: nil

  defp rows_for_user(user_id) do
    from(p in ProfileMemory, where: p.user_id == ^user_id)
    |> Repo.all()
    |> Map.new(&{&1.build_id, &1})
  rescue
    _ -> %{}
  end

  defp rows_for_build(build_id) do
    from(p in ProfileMemory, where: p.build_id == ^build_id)
    |> Repo.all()
    |> Map.new(&{&1.user_id, &1})
  rescue
    _ -> %{}
  end

  # ── the candidates: a person's memory gallery ──────────────────────────────

  @doc """
  Every event in this person's memory gallery: hosted, on, or released from
  after it happened – and a memory already. Newest first. A called-off event
  is nothing that happened, and a hidden one can never be public, so neither
  is a candidate.
  """
  def candidates(user_id) when is_integer(user_id) do
    on_it = from(c in Collaborator, where: c.user_id == ^user_id, select: c.build_id)
    was_on_it = from(a in Attendance, where: a.user_id == ^user_id, select: a.build_id)

    from(b in Build,
      where: is_nil(b.cancelled_at) and b.visibility != "hidden",
      where: b.owner_id == ^user_id or b.id in subquery(on_it) or b.id in subquery(was_on_it),
      order_by: [desc: b.updated_at],
      limit: @scan
    )
    |> Repo.all()
    |> Enum.filter(&Memberships.memory?/1)
    |> drop_declined(user_id)
    |> Enum.sort_by(&{day(&1) || "", &1.id}, :desc)
  rescue
    _ -> []
  end

  def candidates(_), do: []

  # The events this person told "no" are not memories of theirs (H4) – one
  # query for the whole list, never one per event.
  defp drop_declined(builds, user_id) do
    no = Autogenesis.Attendance.declined_many(Enum.map(builds, & &1.id))
    key = to_string(user_id)
    Enum.reject(builds, fn b -> b.owner_id != user_id and MapSet.member?(Map.get(no, b.id, MapSet.new()), key) end)
  end

  @doc "Is this event one of this person's own memories?"
  def candidate?(%Build{} = build, user_id) when is_integer(user_id) do
    build.visibility != "hidden" and is_nil(build.cancelled_at) and
      MapSet.member?(people_ids(build.id), user_id) and Memberships.memory?(build)
  end

  def candidate?(_, _), do: false

  # ── the profile ────────────────────────────────────────────────────────────

  @doc """
  The memories on `subject_id`'s profile, as `viewer_id` gets them: a title,
  an icon, the day, a face, and `mine` when the viewer was there too.

  Events the viewer was at are left out – the card already lists those as
  "events together", and a second strip of the same nights is noise. The
  subject's own card is the exception: there it is the whole list, so a
  person sees their profile the way everybody else does.
  """
  def profile(subject_id, viewer_id) when is_integer(subject_id) do
    rows = rows_for_user(subject_id)
    self? = subject_id == viewer_id

    subject_id
    |> candidates()
    |> Enum.filter(&shown?(&1, subject_id, Map.get(rows, &1.id)))
    |> Enum.flat_map(fn build ->
      mine? = is_integer(viewer_id) and MapSet.member?(people_ids(build.id), viewer_id)

      if mine? and not self?, do: [], else: [Map.put(tile(build), "mine", mine?)]
    end)
    |> Enum.take(@profile_max)
  rescue
    _ -> []
  end

  def profile(_, _), do: []

  @doc """
  The person's own list, for the screen where they choose what their profile
  carries: every candidate with the host's answer, their own, and whether
  they may change either.
  """
  def manage(user_id) when is_integer(user_id) do
    rows = rows_for_user(user_id)

    user_id
    |> candidates()
    |> Enum.map(fn build ->
      row = Map.get(rows, build.id)
      hosting? = host?(build, user_id)

      build
      |> tile(false)
      |> Map.merge(%{
        "public" => public?(build),
        "hosting" => hosting?,
        "shown" => shown?(build, user_id, row)
      })
    end)
  rescue
    _ -> []
  end

  def manage(_), do: []

  @doc """
  Show or hide one memory on this person's profile. Refused for an event that
  is not theirs, and for one whose host keeps the memory private – that is
  the host's wish, and a guest's profile respects it.
  """
  def set_shown(user_id, build_id, shown, door \\ nil)

  def set_shown(user_id, build_id, shown, door) when is_integer(user_id) and is_boolean(shown) do
    with %Build{} = build <- Sandbox.get_build(build_id),
         true <- candidate?(build, user_id) || {:error, "That isn't one of your events."},
         true <- not shown or public?(build) || {:error, "The host keeps this one private."},
         {:ok, _} <- upsert(user_id, build.id, %{shown: shown}) do
      # door: where the switch was – the memories gallery or the person's own
      # profile card (Sep 27 2026; Profile settings no longer has the list).
      door = if door in ~w(gallery profile), do: door, else: "other"
      track("profile_memory_set", user_id, build.id, %{"what" => "shown", "on" => shown, "hosting" => host?(build, user_id), "door" => door})

      if shown, do: Autogenesis.FriendMemories.signal_memory(build.id)
      {:ok, shown?(build, user_id, :read)}
    else
      {:error, msg} when is_binary(msg) -> {:error, msg}
      _ -> {:error, "Couldn't change that just now."}
    end
  end

  def set_shown(_, _, _, _), do: {:error, "Couldn't change that just now."}

  # ── hide from my memories (owner, Sep 25 2026) ─────────────────────────────

  @doc """
  Take one past event out of this person's OWN memories gallery and photo
  album, or bring it back. Only theirs: nobody else's gallery changes. Hiding
  also takes it off their profile (`shown: false`); bringing it back leaves
  the profile as it is – showing it again is its own choice there.

  The caller has already checked this person may see the memory at all
  (`UserChannel.Helpers.memorable/2`).
  """
  def set_hidden(user_id, build_id, hidden) when is_integer(user_id) and is_integer(build_id) and is_boolean(hidden) do
    attrs = if hidden, do: %{hidden: true, shown: false}, else: %{hidden: false}

    with false <- removed?(user_id, build_id),
         {:ok, _} <- upsert(user_id, build_id, attrs) do
      track("memory_hidden_set", user_id, build_id, %{"hidden" => hidden})
      :ok
    else
      true -> {:error, "That one was removed for good."}
      {:error, msg} when is_binary(msg) -> {:error, msg}
      _ -> {:error, "Couldn't change that just now."}
    end
  end

  def set_hidden(_, _, _), do: {:error, "Couldn't change that just now."}

  @doc """
  REMOVE FOR GOOD (owner, Sep 27 2026) – from the Hidden memories page only,
  so only a memory already hidden. It never comes back: off the Hidden list,
  off the profile, and the event no longer reaches this person – the
  per-event mute every fan-out already reads (`EventMutes`), which still lets
  a change of plan or a call-off through, as it does for any mute. Nothing
  about the event changes for anybody else, and nobody is told.
  """
  def remove(user_id, build_id) when is_integer(user_id) and is_integer(build_id) do
    with %ProfileMemory{hidden: true} <- row(user_id, build_id) || {:error, "Hide it first."},
         {:ok, _} <- upsert(user_id, build_id, %{hidden: true, shown: false, removed: true}) do
      Autogenesis.EventMutes.set(build_id, Integer.to_string(user_id), true)
      track("memory_removed", user_id, build_id, %{"hosting" => host_of?(build_id, user_id)})
      :ok
    else
      {:error, msg} when is_binary(msg) -> {:error, msg}
      %ProfileMemory{} -> {:error, "Hide it first."}
      _ -> {:error, "Couldn't change that just now."}
    end
  end

  def remove(_, _), do: {:error, "Couldn't change that just now."}

  defp removed?(user_id, build_id), do: match?(%ProfileMemory{removed: true}, row(user_id, build_id))

  defp host_of?(build_id, user_id) do
    case Sandbox.get_build(build_id) do
      %Build{} = build -> host?(build, user_id)
      _ -> false
    end
  end

  @doc "The ids of the past events this person hid from their own memories."
  def hidden_ids(user_id) when is_integer(user_id) do
    from(p in ProfileMemory, where: p.user_id == ^user_id and p.hidden == true, select: p.build_id)
    |> Repo.all()
    |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  def hidden_ids(_), do: MapSet.new()

  @doc "The ids of the past events this person removed for good – a subset of `hidden_ids/1`."
  def removed_ids(user_id) when is_integer(user_id) do
    from(p in ProfileMemory, where: p.user_id == ^user_id and p.removed == true, select: p.build_id)
    |> Repo.all()
    |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  def removed_ids(_), do: MapSet.new()

  defp upsert(user_id, build_id, attrs) do
    (row(user_id, build_id) || %ProfileMemory{user_id: user_id, build_id: build_id})
    |> ProfileMemory.changeset(attrs)
    |> Repo.insert_or_update()
  end

  # ── the public view ────────────────────────────────────────────────────────

  @doc """
  The media a stranger may see: what the approval gate already lets any
  guest see – every guest's photos with the host's, since Sep 27 2026 (the
  owner: a guest who did not want theirs seen would not have added them).
  Rows the platform cannot attribute to anybody are not anybody's to publish.
  """
  def public_items(%Build{} = build) do
    # UX-AUDIT-6 M2: a photo somebody asked about stays out of what strangers
    # see until a host decides.
    asked = Autogenesis.Moderation.open_photo_refs(build.id)

    build
    |> Autogenesis.Memories.album_items(nil)
    |> Enum.reject(&(to_string(Map.get(&1, "by") || "") == ""))
    |> Enum.reject(&MapSet.member?(asked, to_string(Map.get(&1, "id") || "")))
    # CALLS-PLAN §4.4: a call recording is for the people who were on the
    # call. Never on a public memory, a profile or a friend's alert, whatever
    # the memory's own switch says – it carries faces and voices.
    |> Enum.reject(&(Map.get(&1, "from") == "zoom"))
  rescue
    _ -> []
  end

  def public_items(_), do: []

  @doc """
  One public memory as `Archive.memory/2` shapes it, for somebody who was
  not there – or nil when there is none to show. The same payload the
  memory screen already draws, so there is one screen, not two.
  """
  def public_view(%Build{} = build) do
    if listed?(build) do
      items = public_items(build)
      allowed = MapSet.new(items, &item_key/1)
      urls = MapSet.new(items, &Map.get(&1, "url"))

      case Autogenesis.Archive.memory(build, nil) do
        %{} = memory ->
          came = Map.get(memory, "came") || %{}

          memory
          |> Map.update("media", [], fn media ->
            Enum.filter(List.wrap(media), &MapSet.member?(allowed, item_key(&1)))
          end)
          |> Map.update("art", nil, &public_art(&1, urls, build))
          |> Map.merge(%{
            # Counts stay; names never reach somebody who was not there.
            "came" => %{"count" => Map.get(came, "count"), "names" => nil},
            "can_open" => false,
            "can_pin" => false,
            "public" => true
          })

        _ ->
          nil
      end
    end
  rescue
    _ -> nil
  end

  def public_view(_), do: nil

  defp item_key(item) do
    case Map.get(item, "id") do
      id when is_binary(id) and id != "" -> id
      _ -> "url:" <> to_string(Map.get(item, "url") || "")
    end
  end

  # THE FACE MAY BE A GUEST'S PHOTO. The tile's cover precedence picks a
  # memory photo before the host's cover, and a guest's picture that is not
  # public must not come back as the face of the public view either.
  defp public_art(%{"photo" => url} = art, urls, build) when is_binary(url) do
    if MapSet.member?(urls, url) or url == Map.get(build, :cover_image),
      do: art,
      else: Map.delete(art, "photo")
  end

  defp public_art(art, _urls, _build), do: art

  @doc """
  May this account open the public memory by id? The id alone is not enough –
  ids count up, and walking them must not list every public memory on the
  platform. It opens for somebody who could see it on a profile they are
  allowed to open (`PersonCard.known?/2` about one of the people showing it),
  and for everybody who was there.
  """
  def may_view?(%Build{} = build, viewer_id) when is_integer(viewer_id) do
    listed?(build) and
      (MapSet.member?(people_ids(build.id), viewer_id) or
         Enum.any?(showers(build), &(&1 == viewer_id or Autogenesis.PersonCard.known?(viewer_id, to_string(&1)))))
  rescue
    _ -> false
  end

  def may_view?(_, _), do: false

  # ── the address after the event ────────────────────────────────────────────

  @doc """
  Does the link stop opening the page for somebody who was not there? True
  once the event has happened – except an event added after it happened,
  whose link is how its people add what they have. The join gate asks it
  only of callers who got this far on the link alone.
  """
  def door_closed?(%Build{} = build), do: Map.get(build, :retro) != true and Memberships.happened?(build)
  def door_closed?(_), do: false

  @doc """
  The join's own shape for a closed door: `{:error, :memory_only}` plus a
  funnel row, with whether a public memory is waiting.
  """
  def closed_door(%Build{} = build, viewer) do
    track("memory_door_closed", if(is_integer(viewer), do: viewer), build.id, %{
      "public" => listed?(build),
      "viewer" => if(is_integer(viewer), do: "authed", else: "guest")
    })

    {:error, :memory_only}
  end

  @doc """
  Was this account at the event, for the door? Beyond a member (the gate's
  own first question), somebody released from it after it happened – and
  somebody who took part without ever answering: a ballot cast, a bid placed,
  anything they added to the event's records (MANUAL-LIFECYCLE-AUDIT, Oct 12
  2026: a voter who never tapped Going met the closed door the morning after
  the awards they voted in).
  """
  def was_there?(build_id, user_id) when is_integer(user_id) do
    cond do
      Autogenesis.Attendances.attended?(build_id, user_id) ->
        true

      took_part?(build_id, user_id) ->
        track("memory_door_took_part", user_id, build_id, %{})
        true

      true ->
        false
    end
  end

  def was_there?(_, _), do: false

  # A record of theirs on the event: `created_by` is stamped by the server on
  # every insert, so it cannot be claimed from a client.
  defp took_part?(build_id, user_id) when is_integer(build_id) do
    from(r in Autogenesis.Sandbox.CollectionRecord,
      where: r.build_id == ^build_id and r.created_by == ^user_id
    )
    |> Repo.exists?()
  rescue
    _ -> false
  end

  defp took_part?(_, _), do: false

  @doc """
  A released custom address still inside its hold, as the build it reaches,
  or nil. The resolve door reads this after the live lookup misses.
  """
  def held_build(slug) when is_binary(slug) and slug != "" do
    with %ReleasedAddress{} = row <- Repo.get_by(ReleasedAddress, slug: String.downcase(String.trim(slug))),
         true <- fresh?(row) do
      Sandbox.get_build(row.build_id)
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def held_build(_), do: nil

  @doc """
  May `build_id` claim `slug`? Refused while the name is held for another
  event. Its own event may always have it back; an expired hold is forgotten
  so the claim can go through.
  """
  def claimable?(slug, build_id) when is_binary(slug) do
    case Repo.get_by(ReleasedAddress, slug: String.downcase(String.trim(slug))) do
      nil ->
        true

      %ReleasedAddress{build_id: ^build_id} = row ->
        Repo.delete(row)
        true

      row ->
        if fresh?(row) do
          false
        else
          Repo.delete(row)
          true
        end
    end
  rescue
    _ -> true
  end

  def claimable?(_, _), do: true

  defp fresh?(%ReleasedAddress{released_at: at}) do
    DateTime.diff(DateTime.utc_now(), at, :second) < @address_hold_days * 86_400
  end

  @doc """
  Take the custom address off an event that is now a memory (or called
  off), holding the name for it. `why` is "ended" | "cancelled".
  """
  def release_address(%Build{slug: slug} = build, why) when is_binary(slug) and slug != "" do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.transaction(fn ->
      %ReleasedAddress{}
      |> ReleasedAddress.changeset(%{slug: slug, build_id: build.id, released_at: now})
      |> Repo.insert!(on_conflict: {:replace, [:build_id, :released_at, :updated_at]}, conflict_target: :slug)

      build |> Build.slug_changeset(%{slug: nil}) |> Repo.update!()
    end)
    |> case do
      {:ok, updated} ->
        # The host's handle and the event's path are minted lazily, on the
        # first read of an address. Read it here, at release, so the old
        # name's redirect already has /<handle>/<event> to land on.
        Autogenesis.Addresses.url_for(updated)
        track("custom_address_released", build.owner_id, build.id, %{"why" => why})
        {:ok, updated}

      other ->
        other
    end
  rescue
    e ->
      Logger.warning("PublicMemories: release failed for build #{build.id}: #{Exception.message(e)}")
      {:error, :failed}
  end

  def release_address(build, _why), do: {:ok, build}

  @doc """
  A called-off event put back on gets its custom address back, if the name
  is still held for it. Returns the build either way.
  """
  def restore_address(%Build{slug: nil} = build) do
    case Repo.get_by(ReleasedAddress, build_id: build.id) do
      %ReleasedAddress{} = row ->
        if fresh?(row) and not Memberships.happened?(build) do
          case build |> Build.slug_changeset(%{slug: row.slug}) |> Repo.update() do
            {:ok, updated} ->
              Repo.delete(row)
              track("custom_address_released", build.owner_id, build.id, %{"why" => "restored"})
              updated

            _ ->
              build
          end
        else
          build
        end

      _ ->
        build
    end
  rescue
    _ -> build
  end

  def restore_address(build), do: build

  # ── the end sweep ──────────────────────────────────────────────────────────

  @doc """
  Runs with the lifecycle sweep, every 15 minutes. Two jobs, both keyed on
  the moment an event becomes a memory:

    * every custom address on an event that has happened, or was called off,
      goes back to everybody (held for its old links);
    * every recently-ended event whose memory is public asks
      `FriendMemories` to tell its people's friends – once; the notice rows
      stop a second telling, and the Store stamp stops the asking.
  """
  def sweep_ended(now \\ DateTime.utc_now()) do
    release_ended()
    announce_ended(DateTime.to_date(now))
    :ok
  rescue
    e ->
      Logger.warning("PublicMemories: end sweep failed: #{Exception.message(e)}")
      :ok
  end

  defp release_ended do
    from(b in Build, where: not is_nil(b.slug))
    |> Repo.all()
    |> Enum.each(fn build ->
      cond do
        not is_nil(build.cancelled_at) -> release_address(build, "cancelled")
        Memberships.happened?(build) -> release_address(build, "ended")
        true -> :ok
      end
    end)
  end

  @announced_key "public_memory_announced"

  defp announce_ended(today) do
    from_iso = today |> Date.add(-@announce_window_days) |> Date.to_iso8601()
    to_iso = Date.to_iso8601(today)
    since =
      DateTime.utc_now()
      |> DateTime.add(-@announce_window_days * 86_400, :second)
      |> DateTime.truncate(:second)

    from(b in Build,
      where: is_nil(b.cancelled_at) and b.visibility != "hidden",
      where:
        (b.lifecycle == "dated" and b.lifecycle_param >= ^from_iso and b.lifecycle_param <= ^to_iso) or
          (b.retro == true and b.inserted_at >= ^since),
      select: b
    )
    |> Repo.all()
    |> Enum.each(fn build ->
      if listed?(build) and is_nil(Sandbox.Store.get_raw(build.id, @announced_key, nil)) do
        Sandbox.Store.put_quiet(build.id, @announced_key, %{"at" => DateTime.to_iso8601(DateTime.utc_now())})
        Autogenesis.FriendMemories.signal_memory(build.id)
      end
    end)
  end

  # ── the host's switch changing ─────────────────────────────────────────────

  @doc """
  Called by `EventDetails.settle/3` on every details write, from either door.
  When the EFFECTIVE answer moves it is recorded, and a memory that just
  became public is news to the friends of the people who hold it.
  """
  def changed(before, updated, actor_id) do
    was = public?(before)
    now = public?(updated)

    if was != now or Map.get(before, :memory_public) != Map.get(updated, :memory_public) do
      track("memory_visibility_changed", actor_id, Map.get(updated, :id), %{
        "from" => was,
        "to" => now,
        "explicit" => is_boolean(Map.get(updated, :memory_public))
      })
    end

    if now and not was and match?(%Build{}, updated) and Memberships.memory?(updated) do
      Autogenesis.FriendMemories.signal_memory(updated.id)
    end

    :ok
  rescue
    _ -> :ok
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  @doc false
  def day(build) do
    case Autogenesis.Occurrence.date_of(Autogenesis.Archive.memory_day(build)) do
      %Date{} = d -> Date.to_iso8601(d)
      _ -> nil
    end
  end

  # A title, an icon, the day, and a face a stranger may see: the host's own
  # cover, else the first public picture. Never a guest's photo that is not
  # public – the tile is the first thing on somebody else's profile.
  #
  # `look?` false skips the media read: the owner's own list shows every
  # event they have, and one read per event there buys a picture of their
  # own night they already know.
  @doc false
  def tile(build, look? \\ true) do
    cover =
      case build.cover_image do
        "https://" <> _ = url ->
          url

        _ when not look? ->
          ""

        _ ->
          build
          |> public_items()
          |> Enum.find(&(&1["kind"] == "image"))
          |> case do
            %{"url" => "https://" <> _ = url} -> url
            _ -> ""
          end
      end

    %{
      "id" => build.id,
      "title" => build.title || "Untitled event",
      "icon" => build.icon || "",
      "date" => day(build),
      # DAYS-AND-SLOTS-PLAN §A5: "Fri, Oct 3 – Sun, Oct 5" for an event that
      # ran several days, where the tile would otherwise name its first day.
      "range_label" => Autogenesis.Archive.range_label(build),
      "cover" => cover
    }
  end

  defp track(event, user_id, build_id, props) do
    Autogenesis.Funnel.track(event, %{user_id: user_id, build_id: build_id, props: props})
  rescue
    _ -> :ok
  end
end
