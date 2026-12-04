defmodule Autogenesis.Sandbox do
  @moduledoc """
  The Sandbox context.
  """

  import Ecto.Query, warn: false
  require Logger
  alias Autogenesis.Repo
  alias Autogenesis.Accounts
  alias Autogenesis.Sandbox.{Build, BuildActivityPreference, Collaborator, DispatchEvent}

  # Reaction-as-activity: when someone reacts to your activity, we log a feed
  # event with this action_id, attributed to the reactor. recent_friend_activity
  # surfaces it ONLY to the target author (via payload.target_user_id), so it
  # reads as "liked your activity" — private to the recipient.
  @reaction_action "reacted_to_activity"

  @doc """
  Returns the list of builds.

  ## Examples

      iex> list_builds()
      [%Build{}, ...]

  """
  def list_builds(user_id) do
    query =
      from b in Build,
      left_join: c in Collaborator, on: c.build_id == b.id,
      where: b.owner_id == ^user_id or c.user_id == ^user_id,
      distinct: true,
      order_by: [desc: b.updated_at]

    builds = Autogenesis.Repo.all(query)

    # Decorate each build with this viewer's pin state (a per-user flag on the
    # collaborator row). One extra query, mapped in — keeps the serializer and
    # every list call site unchanged while making `pinned` available everywhere
    # the launcher list is produced.
    pinned = pinned_build_ids(user_id)
    cohosted = cohost_build_ids(user_id)

    Enum.map(builds, fn b ->
      %{b | pinned: MapSet.member?(pinned, b.id), cohost: MapSet.member?(cohosted, b.id)}
    end)
  end

  # The launcher's membership scope (owner OR collaborator)
  # as a query, so the lighter readers below cannot drift from list_builds/1.
  # A subquery rather than list_builds' join + DISTINCT: DISTINCT over a
  # narrowed select cannot ORDER BY a column it does not select (Postgres
  # refuses), and the subquery needs no de-duplication at all.
  defp launcher_scope(user_id) do
    collab_ids = from(c in Collaborator, where: c.user_id == ^user_id, select: c.build_id)

    from b in Build,
      where: b.owner_id == ^user_id or b.id in subquery(collab_ids)
  end

  @doc """
  The same events `list_builds/1` returns, as `%{id, title, icon, visibility}`
  maps — no AST, no prompt, no pin decoration.

  For readers that only need to know WHICH events are the viewer's and what
  to call them (the chat badge). `list_builds/1` loads every
  column of every row, the whole generated tree included, and a home launch
  used to spend it five times over to answer questions an id list answers.
  """
  def list_build_refs(user_id) when is_integer(user_id) do
    from(b in launcher_scope(user_id),
      order_by: [desc: b.updated_at],
      select: %{id: b.id, title: b.title, icon: b.icon, visibility: b.visibility}
    )
    |> Repo.all()
  end

  def list_build_refs(_), do: []

  @doc "One ascending page of launcher membership candidates. Select only the fields needed to verify admission and show the list."
  def page_build_refs(user_id, after_id, limit) do
    from(b in launcher_scope(user_id),
      where: b.id > ^after_id,
      order_by: [asc: b.id],
      limit: ^limit,
      select: struct(b, [:id, :owner_id, :title, :visibility, :door_domain])
    )
    |> Repo.all()
  end

  @doc """
  `list_builds/1` narrowed to `ids` — full rows, but only the ones asked for.

  The authorization is the same membership scope; the narrowing is only so a
  caller that names its builds (the memories wall) does not load every event
  the viewer has in order to pick a handful out of it.
  """
  def list_builds_by_ids(user_id, ids) when is_integer(user_id) and is_list(ids) do
    case Enum.filter(ids, &is_integer/1) do
      [] -> []
      ids -> from(b in launcher_scope(user_id), where: b.id in ^ids) |> Repo.all()
    end
  end

  def list_builds_by_ids(_, _), do: []

  @doc """
  Build titles by id, for a list of ids — one grouped query, nils and
  duplicates tolerated.

  For payloads that name an event beside a row (the alerts timeline) rather
  than drawing the event itself. NOT an access check: the caller has already
  decided this person may see these rows, and a title is the least of what
  the row carries. It exists so a client stops re-deriving a name the server
  knows from a launcher list that does not hold every build.
  """
  def titles_for_builds(ids) when is_list(ids) do
    ids = ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    case ids do
      [] ->
        %{}

      _ ->
        from(b in Build, where: b.id in ^ids, select: {b.id, b.title})
        |> Repo.all()
        |> Map.new()
    end
  rescue
    _ -> %{}
  end

  def titles_for_builds(_), do: %{}

  @doc """
  The set of build ids this user has pinned (via their collaborator row).
  """
  def pinned_build_ids(user_id) when is_integer(user_id) do
    from(c in Collaborator, where: c.user_id == ^user_id and c.pinned == true, select: c.build_id)
    |> Repo.all()
    |> MapSet.new()
  end

  def pinned_build_ids(_), do: MapSet.new()

  @doc "The set of build ids this user co-hosts."
  def cohost_build_ids(user_id) when is_integer(user_id) do
    from(c in Collaborator, where: c.user_id == ^user_id and c.cohost == true, select: c.build_id)
    |> Repo.all()
    |> MapSet.new()
  end

  def cohost_build_ids(_), do: MapSet.new()

  @doc """
  Recent activity by OTHER members across all shared builds this user belongs
  to — the friend activity feed. One query: dispatch_events JOIN users + builds,
  scoped to builds the user owns or collaborates on, excluding their own actions.
  (dispatch_events only exist for shared builds, so no visibility filter needed.)
  """
  def recent_friend_activity(user_id, limit \\ 30) when is_integer(user_id) do
    collab_ids = from(c in Collaborator, where: c.user_id == ^user_id, select: c.build_id)

    from(e in DispatchEvent,
      join: u in Accounts.User,
      on: u.id == e.user_id,
      join: b in Build,
      on: b.id == e.build_id,
      left_join: p in BuildActivityPreference,
      on: p.build_id == e.build_id and p.user_id == e.user_id,
      where:
        e.user_id != ^user_id and
          (b.owner_id == ^user_id or e.build_id in subquery(collab_ids)) and
          (is_nil(p.id) or p.show_activity == true) and
          (e.action_id != @reaction_action or
             fragment("?->>'target_user_id'", e.payload) == ^to_string(user_id)),
      order_by: [desc: e.inserted_at],
      limit: ^limit,
      select: %{
        id: e.id,
        user_id: e.user_id,
        username: u.username,
        email: u.email,
        signature_name: u.signature_name,
        signature_font: u.signature_font,
        action_id: e.action_id,
        payload: e.payload,
        build_id: e.build_id,
        build_title: b.title,
        build_icon: b.icon,
        inserted_at: e.inserted_at
      }
    )
    |> Repo.all()
    |> Enum.map(fn r ->
      %{
        "id" => r.id,
        "user_id" => r.user_id,
        "handle" => activity_handle(r.username, r.email),
        "signature_name" => r.signature_name || activity_handle(r.username, r.email),
        "signature_font" => r.signature_font,
        "action_id" => r.action_id,
        "payload" => r.payload || %{},
        "build_id" => r.build_id,
        "build_title" => r.build_title || "an app",
        "build_icon" => r.build_icon,
        "at" => DateTime.to_iso8601(r.inserted_at)
      }
    end)
    |> attach_reactions(user_id)
  end

  # ---- Activity reactions (lightweight, KV-stored) ----
  #
  # Reactions live in each build's KV Store under the key "activity_reactions":
  #
  #     %{ "<event_id>" => %{ "👍" => [user_id, ...], "🎉" => [...] }, ... }
  #
  # No DB migration: it's per-build view-adjacent data. The feed reads each
  # distinct build's map once and attaches, per event, a count-by-emoji map
  # plus the list of emoji THIS viewer has used (for highlight + toggle).
  @reactions_key "activity_reactions"

  defp attach_reactions(events, user_id) do
    by_build =
      events
      |> Enum.map(& &1["build_id"])
      |> Enum.uniq()
      |> Map.new(fn bid ->
        {bid, Autogenesis.Sandbox.Store.get_raw(bid, @reactions_key, %{})}
      end)

    Enum.map(events, fn e ->
      emap =
        by_build
        |> Map.get(e["build_id"], %{})
        |> Map.get(to_string(e["id"]), %{})

      {counts, mine} = reaction_summary(emap, user_id)
      Map.merge(e, %{"reactions" => counts, "my_reactions" => mine})
    end)
  end

  # emap: %{"👍" => [uid, ...], ...} -> {%{"👍" => count}, ["👍" reacted-by-me]}
  defp reaction_summary(emap, user_id) when is_map(emap) do
    counts = Map.new(emap, fn {emoji, uids} -> {emoji, length(uids)} end)
    mine = for {emoji, uids} <- emap, user_id in uids, do: emoji
    {counts, mine}
  end

  defp reaction_summary(_, _), do: {%{}, []}

  @doc """
  Toggle one viewer's `emoji` reaction on `event_id` within `build_id`.
  Returns `{counts, my_reactions}` for that event after the toggle.
  """
  def toggle_activity_reaction(build_id, event_id, emoji, user_id)
      when is_integer(build_id) and is_binary(emoji) and is_integer(user_id) do
    key = to_string(event_id)
    all = Autogenesis.Sandbox.Store.get_raw(build_id, @reactions_key, %{})
    emap = Map.get(all, key, %{})
    uids = Map.get(emap, emoji, [])

    uids = if user_id in uids, do: List.delete(uids, user_id), else: [user_id | uids]
    emap = if uids == [], do: Map.delete(emap, emoji), else: Map.put(emap, emoji, uids)
    all = if emap == %{}, do: Map.delete(all, key), else: Map.put(all, key, emap)

    Autogenesis.Sandbox.Store.put(build_id, @reactions_key, all)
    reaction_summary(emap, user_id)
  end

  @doc """
  Record (idempotently) that `reactor_id` reacted with `emoji` to activity
  `event_id`. Stored as a DispatchEvent attributed to the reactor; it surfaces
  ONLY in the target author's feed. No broadcast — the author sees it next time
  they load their activity feed. No-op if the event is the reactor's own.
  """
  def log_reaction_to_activity(build_id, reactor_id, event_id, emoji)
      when is_integer(build_id) and is_integer(reactor_id) and is_binary(emoji) do
    case Repo.get(DispatchEvent, event_id) do
      %DispatchEvent{user_id: target_id}
      when is_integer(target_id) and target_id != reactor_id ->
        # Replace any prior identical reaction event so re-toggling can't dupe.
        remove_reaction_to_activity(build_id, reactor_id, event_id, emoji)

        result =
          %DispatchEvent{}
          |> DispatchEvent.changeset(%{
            build_id: build_id,
            user_id: reactor_id,
            action_id: @reaction_action,
            payload: %{
              "target_user_id" => target_id,
              "target_event_id" => event_id,
              "emoji" => emoji
            },
            inserted_at: DateTime.utc_now()
          })
          |> Repo.insert()

        # Live-push ONLY to the target so their feed + badge update immediately.
        case result do
          {:ok, event} -> push_activity_event_to_user(event, target_id)
          _ -> :ok
        end

        result

      _ ->
        {:ok, :skipped}
    end
  end

  @doc "Remove the reaction-as-activity event for this reactor/event/emoji."
  def remove_reaction_to_activity(build_id, reactor_id, event_id, emoji)
      when is_integer(build_id) and is_integer(reactor_id) and is_binary(emoji) do
    from(e in DispatchEvent,
      where:
        e.build_id == ^build_id and e.user_id == ^reactor_id and
          e.action_id == ^@reaction_action and
          fragment("?->>'target_event_id'", e.payload) == ^to_string(event_id) and
          fragment("?->>'emoji'", e.payload) == ^emoji
    )
    |> Repo.delete_all()

    :ok
  end

  def show_activity?(build_id, user_id) when is_integer(build_id) and is_integer(user_id) do
    case Repo.get_by(BuildActivityPreference, build_id: build_id, user_id: user_id) do
      %BuildActivityPreference{show_activity: value} -> value
      nil -> true
    end
  end

  @doc "Build ids the user is a member of (owner OR collaborator), de-duped."
  def member_build_ids(user_id) when is_integer(user_id) do
    owned = Repo.all(from b in Build, where: b.owner_id == ^user_id, select: b.id)
    collab = Repo.all(from c in Collaborator, where: c.user_id == ^user_id, select: c.build_id)
    Enum.uniq(owned ++ collab)
  end

  # Build the feed-shaped map for a freshly-logged DispatchEvent and broadcast
  # it to everyone watching that build's activity topic. Subscribing
  # UserChannels filter out the actor themselves before pushing to the client.
  defp broadcast_activity_event(%{build_id: bid, user_id: uid} = event)
       when is_integer(bid) and is_integer(uid) do
    if show_activity?(bid, uid) do
      user =
        Repo.one(
          from u in Accounts.User,
            where: u.id == ^uid,
            select: %{
              username: u.username,
              email: u.email,
              signature_name: u.signature_name,
              signature_font: u.signature_font
            }
        )

      build =
        Repo.one(from b in Build, where: b.id == ^bid, select: %{title: b.title, icon: b.icon})

      if user && build do
        shaped = %{
          "id" => event.id,
          "user_id" => uid,
          "handle" => activity_handle(user.username, user.email),
          "signature_name" => user.signature_name || activity_handle(user.username, user.email),
          "signature_font" => user.signature_font,
          "action_id" => event.action_id,
          "payload" => event.payload || %{},
          "build_id" => bid,
          "build_title" => build.title || "an app",
          "build_icon" => build.icon,
          "at" => DateTime.to_iso8601(event.inserted_at),
          "reactions" => %{},
          "my_reactions" => []
        }

        Phoenix.PubSub.broadcast(
          Autogenesis.PubSub,
          "build_activity:#{bid}",
          {:activity_event, shaped}
        )
      end
    end
  end

  defp broadcast_activity_event(_), do: :ok

  # Push a feed event to ONE user's channel only (their per-user topic), used
  # for reaction-as-activity which is private to the recipient. The user
  # channel's {:activity_event, _} handler turns this into an "activity_event"
  # client push (which increments the activity badge + prepends to the feed).
  defp push_activity_event_to_user(%{build_id: bid, user_id: uid} = event, target_id)
       when is_integer(target_id) do
    user =
      Repo.one(
        from u in Accounts.User,
          where: u.id == ^uid,
          select: %{
            username: u.username,
            email: u.email,
            signature_name: u.signature_name,
            signature_font: u.signature_font
          }
      )

    build =
      Repo.one(from b in Build, where: b.id == ^bid, select: %{title: b.title, icon: b.icon})

    if user && build do
      shaped = %{
        "id" => event.id,
        "user_id" => uid,
        "handle" => activity_handle(user.username, user.email),
        "signature_name" => user.signature_name || activity_handle(user.username, user.email),
        "signature_font" => user.signature_font,
        "action_id" => event.action_id,
        "payload" => event.payload || %{},
        "build_id" => bid,
        "build_title" => build.title || "an app",
        "build_icon" => build.icon,
        "at" => DateTime.to_iso8601(event.inserted_at),
        "reactions" => %{},
        "my_reactions" => []
      }

      Phoenix.PubSub.broadcast(
        Autogenesis.PubSub,
        "user_friend_events_#{target_id}",
        {:activity_event, shaped}
      )
    end
  end

  defp push_activity_event_to_user(_, _), do: :ok

  # Never the email's local part (Sep 2026) – see `User.display_handle/1`.
  defp activity_handle(u, _e) when is_binary(u) and u != "", do: u
  defp activity_handle(_, _), do: "Someone"

  # Non-integer callers (nil on a guest socket, or a "guest:" token) are never
  # collaborators — and `== ^nil` in Ecto raises, so guard here rather than in
  # every channel handler that threads a unified member id through.
  def collaborator?(build_id, user_id) when is_integer(user_id) do
    Autogenesis.Repo.exists?(
      from c in Autogenesis.Sandbox.Collaborator,
        where: c.build_id == ^build_id and c.user_id == ^user_id
    )
  end

  def collaborator?(_build_id, _user_id), do: false

  # ── HOST-PLAN §2: co-hosts (platform elevation on the collaborator row) ──

  @doc "True if `user_id` is a co-host (an elevated collaborator) of the build."
  def cohost?(build_id, user_id) when is_integer(user_id) do
    Autogenesis.Repo.exists?(
      from c in Autogenesis.Sandbox.Collaborator,
        where: c.build_id == ^build_id and c.user_id == ^user_id and c.cohost == true
    )
  end

  def cohost?(_build_id, _user_id), do: false

  @doc """
  Owner OR co-host — the HOST gate (Blast, RSVP switches, lock-in, next
  round, event details). Takes the build struct so the owner check stays a
  field read; the co-host check is one exists? query.
  """
  def host?(%Build{owner_id: owner_id} = build, user_id) when is_integer(user_id) do
    owner_id == user_id or cohost?(build.id, user_id)
  end

  def host?(_build, _user_id), do: false

  @doc "Account ids of the build's co-hosts."
  def cohost_user_ids(build_id) do
    # Read-through an open ReadScope, for `audience_user_ids/1`'s reason and
    # then some: the roster asks (to tag the co-host chip), `Rsvps.host_keys/1`
    # asks (to subtract them from everybody who owes an answer), and the desk
    # composes both. One tiny per-build list, previously read once per asker.
    Autogenesis.ReadScope.fetch({:cohost_user_ids, build_id}, fn ->
      Repo.all(
        from c in Autogenesis.Sandbox.Collaborator,
          where: c.build_id == ^build_id and c.cohost == true,
          select: c.user_id
      )
    end)
  end

  @doc """
  Elevate (or demote) an existing collaborator to co-host. Owner-gated by
  the channel. The person must already be a member — an elevation is never
  an invitation. Returns {:ok, collaborator} | {:error, :not_a_member | changeset}.
  """
  def set_cohost(build_id, user_id, cohost?) when is_integer(user_id) and is_boolean(cohost?) do
    case Repo.get_by(Collaborator, build_id: build_id, user_id: user_id) do
      nil ->
        {:error, :not_a_member}

      # The host naming somebody who came by the link a co-host is the host
      # deciding they belong: their standing becomes "approved", and stays so
      # if the elevation is later taken back.
      collab ->
        collab
        |> Collaborator.cohost_changeset(cohost?)
        |> then(fn cs ->
          if cohost? and collab.source == "link",
            do: Ecto.Changeset.put_change(cs, :source, "approved"),
            else: cs
        end)
        |> Repo.update()
        |> tap(fn
          {:ok, _} -> host_team_changed(build_id)
          _ -> :ok
        end)
    end
  end

  # ── HOST-PLAN §2: event details ──

  @doc """
  Write the event-details columns through the guarded changeset (never
  client attrs). `attrs` keys are the column names as strings or atoms.
  Returns {:ok, build} | {:error, changeset}.
  """
  def set_event_details(build_id, attrs, opts \\ []) when is_map(attrs) do
    build = get_build!(build_id)

    build
    |> event_details_changeset(attrs, opts)
    |> Repo.update()
    |> geocode_location()
    |> mirror_goal_target()
    |> index_pulse_currency()
    |> announce_change(build)
    # UX-AUDIT-6 H1: on the public page for the first time – followers hear.
    |> Autogenesis.HostAudience.maybe_tell_followers()
  end

  @doc "Prepare the same native detail changeset for immediate and staged publication."
  def event_details_changeset(build, attrs, opts) do
    attrs = check_in_with_a_cap(build, attrs, !opts[:preview])
    Build.details_changeset(build, stamp_currency(attrs, build, opts))
  end

  # A ROOM WITH A LIMIT HAS A DOOR (owner, Oct 2 2026; walk Journey 15). On
  # the restaurant's opening night "Check people in" was nowhere until the
  # host found its switch at the foot of Who. An event that limits its spots
  # is the event that counts who comes in, so the limit's first write turns
  # the door on with it. A host who has ever set the door themselves keeps
  # their choice (`"check_in_chosen"`), whichever way it went.
  defp check_in_with_a_cap(build, attrs, record?) do
    cap =
      case attrs["capacity"] || attrs[:capacity] do
        n when is_integer(n) -> n
        s when is_binary(s) -> with({n, _} <- Integer.parse(s), do: n, else: (_ -> nil))
        _ -> nil
      end

    chosen? = Map.has_key?(attrs, "check_in") or Map.has_key?(attrs, :check_in)

    cond do
      chosen? ->
        if record?, do: Autogenesis.Sandbox.Store.put_quiet(build.id, "check_in_chosen", %{"at" => DateTime.to_iso8601(DateTime.utc_now())})
        attrs

      is_integer(cap) and cap > 0 and Map.get(build, :capacity) in [nil, 0] and Map.get(build, :check_in) != true and
          (is_nil(build.id) or is_nil(Autogenesis.Sandbox.Store.get_raw(build.id, "check_in_chosen", nil))) ->
        if record?, do: Autogenesis.Funnel.track("check_in_offered", %{build_id: build.id, props: %{"door" => "capacity"}})
        Map.put(attrs, if(is_map_key(attrs, "capacity"), do: "check_in", else: :check_in), true)

      true ->
        attrs
    end
  rescue
    _ -> attrs
  end

  # WHOSE MONEY IS IT.
  #
  # All three clients used to send `cost_currency: "USD"` alongside a cost —
  # hardcoded, in three files — so `$context.event.currency` was only ever ""
  # or "USD" and a host in London got a "$" on their target, their per-head
  # cost, their share card and their pulse. The platform already knew better:
  # `Locale.derived_facets/2` is the table `$context.caller_currency` comes
  # from.
  #
  # THE OWNER'S, NOT THE EDITOR'S. The currency belongs to the event, and the
  # event belongs to its owner, so a co-host in Paris editing a New York
  # event's cost must not re-denominate it.
  #
  # ONLY ON A REAL SIGNAL, and only once: with neither a stored locale nor a
  # caller's device tag, nothing is stamped and `Autogenesis.Money` prints the
  # number with no symbol, which is its own rule — a guessed symbol is not a
  # smaller error than no symbol, it is a wrong fact about money. And an event
  # that already carries a currency keeps it, so this can never re-denominate
  # a page after the fact.
  # A COST IS MONEY. A TARGET IS NOT NECESSARILY. `outcome_target` was in this
  # list for one day and it was wrong: an `amount` outcome is the kind for every
  # quantity goal the platform has — 1,000 miles, 500 books, 200 hours — and
  # stamping a currency off the target alone made the host's own "1000" the
  # signal that turned their mile count into "$1,000" on the rail, the desk and
  # the public share card. Found by a route-test build. An event that charges
  # money still stamps from cost_per_person, and a fundraiser whose host never
  # sets a cost keeps the honest no-symbol formatting Money.format/2 gives it.
  @money_fields ~w(cost_per_person)

  defp stamp_currency(attrs, build, opts) do
    with true <- Enum.any?(@money_fields, &present?(Map.get(attrs, &1))),
         false <- present?(Map.get(attrs, "cost_currency")),
         false <- present?(Map.get(build, :cost_currency)),
         code when is_binary(code) <- owner_currency(build, opts) do
      Map.put(attrs, "cost_currency", code)
    else
      _ -> attrs
    end
  end

  defp present?(v) when is_binary(v), do: String.trim(v) != ""
  defp present?(v) when is_number(v), do: true
  defp present?(_), do: false

  defp owner_currency(build, opts) do
    stored =
      case Map.get(build, :owner_id) do
        id when is_integer(id) ->
          case Autogenesis.Accounts.get_user(id) do
            nil -> nil
            user -> Autogenesis.Accounts.User.locale(user)
          end

        _ ->
          nil
      end

    # The caller's device tag is only usable when the caller IS the owner, so
    # the caller passes it and this never guesses at who is asking.
    device = Keyword.get(opts, :owner_locale)

    case {stored, device} do
      {nil, nil} ->
        nil

      _ ->
        Autogenesis.Locale.display_facets(stored_locale: stored, device_locale: device)
        |> Map.get("currency")
    end
  end

  # STATS-PLAN §2.1: the host's finish line is a build column, so a page can
  # only show progress toward it if the platform puts the number where the
  # tree can read it. This is the door every detail edit passes through, so
  # moving the goalposts moves the page's target too — the alternative is a
  # baked number that stops agreeing with the manager the first time it is
  # changed. No-op for a page that declares no "goal_target".
  defp mirror_goal_target({:ok, updated} = ok) do
    Autogenesis.Outcome.mirror_goal(updated)
    ok
  end

  defp mirror_goal_target(other), do: other

  # The rail's headline is resolved inside the state write path, which must not
  # load a build to find out whether a number is money. The currency moves only
  # here, so it is indexed here — beside the template it formats.
  defp index_pulse_currency({:ok, updated} = ok) do
    Autogenesis.Pulse.set_currency(updated.id, Map.get(updated, :cost_currency))
    # The outcome KIND travels the same road for the same reason: only an
    # `amount` outcome's target is money, and the resolver cannot ask.
    Autogenesis.Pulse.set_outcome_kind(updated.id, Autogenesis.Outcome.kind_for(updated))
    ok
  end

  defp index_pulse_currency(other), do: other

  # ANNOUNCE-PLAN §1: the two writers of the material facts (this and
  # `set_when/2`) are also the only two places that still hold the row as it
  # was, which is what the audience was told. Every door — the details sheet,
  # the manager's own `set_event_details` / `set_when` verbs, a DatePoll
  # lock-in — passes through one of them, so the notice cannot be bypassed by
  # adding a caller. Nothing is SENT here: this records that something is
  # owed, and the host says it.
  # CALLS-PLAN §3.3: every writer of the date, the time and the details passes
  # here (details, set_lifecycle, set_when), so it is also where the event's
  # Mimi-made Zoom meeting hears that the event changed. A no-op – one Store
  # read – for an event with no such meeting.
  @doc "Settle the announcement watermark and queue managed-call sync in the event writer's transaction."
  def announce_change(result, before, opts \\ [])
  def announce_change({:ok, updated}, %Build{} = before, opts) do
    result = Autogenesis.Announce.record_change(before, updated)
    if opts[:strict] do
      {:ok, settled} = result
      changed? = Autogenesis.Announce.snapshot(before) != Autogenesis.Announce.snapshot(updated)
      if changed? and settled.revision != (before.revision || 0) + 1,
        do: raise("Could not record event revision")
      if Autogenesis.Calls.get(updated.id),
        do: %{"build_id" => updated.id} |> Autogenesis.Workers.CallSync.new() |> Oban.insert!()
    else
      Autogenesis.Calls.changed(updated.id)
    end
    result
  end

  def announce_change(other, _before, _opts), do: other

  @doc "Finish native derived indexes for committed event details outside the draft transaction."
  def refresh_event_details(%Build{} = build) do
    {:ok, build} |> geocode_location() |> mirror_goal_target() |> index_pulse_currency()
  end


  @doc """
  ANNOUNCE-PLAN §3 — call it off, or put it back on. Owner-only at the
  channel; the write itself is here because `cancelled_at` is a platform
  column and generated logic must never reach it.

  Nothing is destroyed: the page, the answers, the chat and the guest list
  are all exactly where they were, which is the whole difference between this
  and `delete_build`. Telling the guests is the caller's job (through
  `Autogenesis.Announce`) — the same rule every other change follows.
  """
  def set_cancelled(build_id, cancelled?, reason \\ nil) do
    build = get_build!(build_id)

    attrs =
      if cancelled? do
        %{cancelled_at: DateTime.utc_now() |> DateTime.truncate(:second), cancelled_reason: reason}
      else
        %{cancelled_at: nil, cancelled_reason: nil}
      end

    build
    |> Build.cancel_changeset(attrs)
    |> Repo.update()
    |> case do
      {:ok, updated} ->
        # The calendar has to hear about this even if the host never sends a
        # word: a cancelled VEVENT with a stale SEQUENCE is ignored.
        # PUBLIC-MEMORIES-PLAN: calling it off releases its custom address
        # (the end sweep's job); putting it back on takes the name back while
        # it is still held for it.
        updated = if cancelled?, do: updated, else: Autogenesis.PublicMemories.restore_address(updated)

        # CALLS-PLAN §3.3: called off → the Zoom meeting Mimi made is deleted
        # (without Zoom's own email); put back on → a new one.
        Autogenesis.Calls.changed(updated.id)

        # UX-AUDIT-9 H2: the host's own world-reading alerts stand down NOW,
        # with a sentence saying why, rather than on the next daily sweep —
        # otherwise an event called off on Wednesday still fires its "tell me
        # if it drops below 5°" on Thursday night about a Friday that is not
        # happening. Paused, never deleted; this runs in both directions, so
        # putting the event back on brings them back in the same breath.
        Autogenesis.DataWindow.sweep_rules_for(updated)

        updated
        |> Build.announce_changeset(%{revision: (updated.revision || 0) + 1})
        |> Repo.update()

      other ->
        other
    end
  rescue
    e -> {:error, e}
  end

  # CARE-PLAN §2b: an address without coordinates gets them once, here (the
  # only writer of `location`), through the cached geocoder — so the world
  # readers, the .ics GEO line and the Map markers all have a pin. A failed
  # lookup leaves the row as it was; the readers then stay silent rather
  # than guessing the city.
  defp geocode_location({:ok, %Build{location: %{"address" => addr} = loc} = build})
       when is_binary(addr) and addr != "" do
    if (is_number(loc["lat"]) and is_number(loc["lon"])) or not Autogenesis.Geoapify.configured?() or
         Application.get_env(:autogenesis, :geocode_event_details, true) == false do
      {:ok, build}
    else
      case Autogenesis.Geoapify.geocode(addr) do
        {:ok, %{"lat" => lat, "lon" => lon}} when is_number(lat) and is_number(lon) ->
          pinned = Map.merge(loc, %{"lat" => lat, "lon" => lon})

          # The address may have changed while the geocoder was answering.
          from(b in Build, where: b.id == ^build.id and b.location == ^loc)
          |> Repo.update_all(set: [location: pinned])
          {:ok, get_build!(build.id)}

        _ ->
          {:ok, build}
      end
    end
  rescue
    _ -> {:ok, build}
  end

  defp geocode_location(other), do: other

  @doc "True if the user is the build OWNER or a collaborator — i.e. allowed to receive in-app notifications for it. Guards the `notify` action against spamming arbitrary users."
  def member?(build_id, user_id) when is_integer(user_id) do
    Autogenesis.Repo.exists?(
      from b in Autogenesis.Sandbox.Build,
        where: b.id == ^build_id and b.owner_id == ^user_id
    ) or collaborator?(build_id, user_id)
  end

  def member?(_build_id, _user_id), do: false

  @doc """
  HAVE THESE TWO BEEN AT AN EVENT TOGETHER — any event, ever.

  `member?/2` asks about ONE build, which is the right question everywhere a
  reference lives on a page. This is the question a surface OUTSIDE an event
  has to ask instead: tapping somebody's name in a friends list has no build to
  be a member of, and "we were at the same thing" is the relationship that
  earns seeing their handles (CapabilityPolicy's `:circle`).

  TWO THINGS HAVE TO BE TRUE OF THAT EVENT, and neither used to be asked
  (Sep 17 2026):

    * BOTH are on it as members — the owner, a co-host, or a collaborator whose
      `source` is not "link". Tapping a group-chat link and voting on a date
      put an account on the list; it did not make every other account there
      somebody they know. Before this, one vote was a way to open the name,
      avatar, pronouns and handles of everyone on an event of hundreds.
    * The event's guest-list setting lets the viewer see the subject there
      (`GuestPrivacy.list_allowed?/2`, or the subject is one of its hosts, who
      are never hidden). On a hosts-only list, sharing the event is not having
      seen each other at it.

  One query for the candidate events (newest first, capped — a relationship
  only needs one), then the per-event list gate.
  """
  @share_scan_cap 25

  def share_any_build?(a, b) when is_integer(a) and is_integer(b) do
    standing = fn uid ->
      from(c in Collaborator,
        where: c.user_id == ^uid and (c.source != "link" or c.cohost == true),
        select: c.build_id
      )
    end

    from(bd in Build,
      where: bd.owner_id == ^a or bd.id in subquery(standing.(a)),
      where: bd.owner_id == ^b or bd.id in subquery(standing.(b)),
      order_by: [desc: bd.updated_at],
      limit: @share_scan_cap
    )
    |> Repo.all()
    |> Enum.any?(fn build ->
      Autogenesis.GuestPrivacy.host?(build, b) or Autogenesis.GuestPrivacy.host?(build, a) or
        Autogenesis.GuestPrivacy.list_allowed?(build, a)
    end)
  rescue
    _ -> false
  end

  def share_any_build?(_a, _b), do: false

  # ── HOW PEOPLE GET ON THE LIST (Sep 17 2026) ──────────────────────────────

  # "link" is the one source that is NOT a membership. Order is irrelevant;
  # the list is the vocabulary `add_member/3` accepts.
  # "team" (TEAMS-PLAN §2): a seat the event's team gave an organizer.
  @member_sources ~w(invite approved claim owner_copy link team)

  @doc "The recorded ways onto an event's list (see `Collaborator`'s `source`)."
  def member_sources, do: @member_sources

  @doc """
  The `source` of this account's row on the build, or nil (no row, or the owner).
  """
  def member_source(build_id, user_id) when is_integer(user_id) do
    Repo.one(
      from c in Collaborator,
        where: c.build_id == ^build_id and c.user_id == ^user_id,
        select: c.source
    )
  end

  def member_source(_build_id, _user_id), do: nil

  @doc """
  A MEMBER, as every privilege means it: the owner, a co-host, or a
  collaborator who was invited, approved, redeemed a code or was put on a copy.
  Somebody who only took part through the link is on the list (the rail, the
  roster, the reminders) and is NOT this. Every member-only door asks this and
  never the bare `collaborator?/2`.
  """
  def full_member?(%Build{} = build, user_id) when is_integer(user_id) do
    build.owner_id == user_id or full_collaborator?(build.id, user_id)
  end

  def full_member?(build_id, user_id) when is_integer(build_id) and is_integer(user_id) do
    Repo.exists?(from b in Build, where: b.id == ^build_id and b.owner_id == ^user_id) or
      full_collaborator?(build_id, user_id)
  end

  def full_member?(_build, _user_id), do: false

  defp full_collaborator?(build_id, user_id) do
    Repo.exists?(
      from c in Collaborator,
        where:
          c.build_id == ^build_id and c.user_id == ^user_id and
            (c.source != "link" or c.cohost == true)
    )
  end

  @doc """
  DOES THIS ACCOUNT'S PLACE ON THE LIST STILL OPEN THE DOOR on the build's
  current rung? A member always; somebody who came by the link only while the
  link is open. The join tier table and the private switch both ask this, so
  "who is in" has one answer.
  """
  def admitted_member?(%Build{} = build, user_id) when is_integer(user_id) do
    case Repo.one(
           from c in Collaborator,
             where: c.build_id == ^build.id and c.user_id == ^user_id,
             select: {c.source, c.cohost}
         ) do
      nil -> false
      # TEAMS-PLAN §1: on the domain rung, only while they are at the domain.
      {"link", false} -> Autogenesis.Visibility.door_admits_account?(build, user_id)
      _ -> true
    end
  end

  def admitted_member?(_build, _user_id), do: false

  @doc """
  TOOK PART — an account's identity-bearing act on an event (RSVP, a chat
  message, a date vote, a waitlist spot, a guestbook line, a photo, a pay tap)
  puts them on its list with source "link", so they get the guest experience
  an account deserves: the People sheet, reminders, the rail, co-host
  eligibility. It is NOT a membership (`full_member?/2`), and the old
  docstring's promise that this "never widens access" was false while it was
  one: the row it wrote was the same row an accepted invitation writes.

  Call it only AFTER the act succeeded — a junk vote is not taking part.
  Refused on a rung the link does not open (a page left open after the host
  went invite-only), and for somebody not allowed back. Returns `:ok`,
  `{:error, :removed}` or `{:error, :not_admitted}`.
  """
  def record_participation(%Build{} = build, user_id) when is_integer(user_id),
    do: add_member(build, user_id, "link")

  def record_participation(_build, _user_id), do: :ok

  @doc """
  Put an account on the build's list with the way they got there. Idempotent;
  the owner is never inserted. An existing "link" row is RAISED to the new
  source (an invitation accepted, an approval, a claimed code) and never
  lowered. Returns `:ok` | `{:error, :removed}` | `{:error, :not_admitted}`.
  """
  def add_member(%Build{} = build, user_id, source)
      when is_integer(user_id) and source in @member_sources do
    existing = member_source(build.id, user_id)

    cond do
      build.owner_id == user_id ->
        :ok

      existing == "link" and source != "link" ->
        set_member_source(build.id, user_id, source)
        :ok

      not is_nil(existing) ->
        :ok

      # NOT ALLOWED BACK (Autogenesis.EventBans). The one write every
      # identity-bearing act funnels through, so a page left open after a ban
      # (or an identity merge) never re-adds them to the roster.
      Autogenesis.EventBans.banned?(build.id, user_id) ->
        {:error, :removed}

      source == "link" and not Autogenesis.Visibility.door_admits_account?(build, user_id) ->
        {:error, :not_admitted}

      true ->
        case Repo.insert(%Collaborator{build_id: build.id, user_id: user_id, source: source},
               on_conflict: :nothing
             ) do
          {:ok, %Collaborator{id: id}} when not is_nil(id) ->
            Phoenix.PubSub.broadcast(
              Autogenesis.PubSub,
              "build_#{build.id}",
              {:collaborator_added, user_id}
            )

            # …and the joiner's OWN home rail: the event moves from a
            # friend's "From <name>" row (or nowhere) to a joined row without
            # a page refresh.
            Phoenix.PubSub.broadcast(
              Autogenesis.PubSub,
              "user_builds_#{user_id}",
              {:build_joined, build}
            )

            Autogenesis.Funnel.track("member_joined", %{
              user_id: user_id,
              build_id: build.id,
              props: %{"source" => source, "subject" => "account", "visibility" => build.visibility}
            })

            if source == "link", do: Autogenesis.HostNews.joined_by_link(build.id, user_id)

            :ok

          _ ->
            :ok
        end
    end
  end

  def add_member(_build, _user_id, _source), do: :ok

  @doc "Set an existing row's source (the host kept them, an invite landed)."
  def set_member_source(build_id, user_id, source)
      when is_integer(user_id) and source in @member_sources do
    from(c in Collaborator, where: c.build_id == ^build_id and c.user_id == ^user_id)
    |> Repo.update_all(set: [source: source])

    :ok
  end

  @doc """
  THE KEEP-THEM QUESTION: everybody on the list who only came by the link —
  accounts (not co-hosts) and named guests — as `%{"key", "kind", "name"}`,
  the People sheet's unified key shape.
  """
  def link_participants(build_id) do
    build = get_build(build_id)

    accounts =
      Repo.all(
        from c in Collaborator,
          where: c.build_id == ^build_id and c.source == "link" and c.cohost == false,
          order_by: [asc: c.inserted_at],
          select: c.user_id
      )
      # TEAMS-PLAN §1: going to the domain door keeps everybody at the domain
      # in without asking; the question is only about the rest.
      |> Enum.reject(&(build && build.visibility == "domain" and Autogenesis.Visibility.door_admits_account?(build, &1)))

    guests =
      build_id
      |> Autogenesis.Participants.list_link()
      |> Enum.reject(&(build && build.visibility == "domain" and Autogenesis.Visibility.door_admits_participant?(build, &1)))
    keys = Enum.map(accounts, &to_string/1) ++ Enum.map(guests, & &1.token)
    names = Autogenesis.Rsvps.member_names(build_id, keys)
    guest_names = Map.new(guests, &{&1.token, &1.name})

    Enum.map(accounts, fn uid ->
      %{"key" => to_string(uid), "kind" => "account", "name" => Map.get(names, to_string(uid)) || "Someone"}
    end) ++
      Enum.map(guests, fn p ->
        %{"key" => p.token, "kind" => "participant", "name" => Map.get(names, p.token) || Map.get(guest_names, p.token) || "Guest"}
      end)
  rescue
    _ -> []
  end

  @doc """
  The host kept these link participants: accounts and guests become
  "approved" members. `keys` are unified keys; returns how many changed.
  """
  def keep_link_participants(build_id, keys) when is_list(keys) do
    {accounts, tokens} =
      Enum.split_with(keys, fn k -> match?({_, ""}, Integer.parse(to_string(k))) end)

    ids = Enum.map(accounts, &String.to_integer(to_string(&1)))

    {n, _} =
      from(c in Collaborator,
        where: c.build_id == ^build_id and c.user_id in ^ids and c.source == "link"
      )
      |> Repo.update_all(set: [source: "approved"])

    n + Autogenesis.Participants.approve_link(build_id, Enum.map(tokens, &to_string/1))
  end

  @doc """
  Removes a collaborator from a build.
  """
  def remove_collaborator(build_id, user_id) do
    case Repo.get_by(Collaborator, build_id: build_id, user_id: user_id) do
      nil -> 
        {:error, "Collaborator not found"}
        
      collab ->
        result = Repo.delete(collab)
        # A co-host leaving shrinks the hosting team: the co-hosts chat may
        # close for the ones left (`HostChat`).
        if collab.cohost and match?({:ok, _}, result), do: host_team_changed(build_id)
        result
    end
  end

  # THE CO-HOSTS CHAT (owner, Sep 25 2026): every open copy of the event asks
  # what the hosts' room now is for its own viewer (BuildChannel's
  # `:host_chat_team`). Raw PubSub rather than the channel's helper: this is
  # the core, and it only says that something changed.
  defp host_team_changed(build_id) do
    Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build_id}", :host_chat_team)
  rescue
    _ -> :ok
  end
  
  @doc """
  Gets a single build.

  Raises `Ecto.NoResultsError` if the Build does not exist.

  ## Examples

      iex> get_build!(123)
      %Build{}

      iex> get_build!(456)
      ** (Ecto.NoResultsError)

  """
  def get_build!(id) do
    # Inside an Autogenesis.ReadScope the row is read once per request (the
    # desk's modules each fetched it for themselves). Outside one, unchanged.
    if Autogenesis.ReadScope.active?(:build) do
      case cached_build(id) do
        nil -> raise Ecto.NoResultsError, queryable: Build
        build -> build
      end
    else
      Repo.get!(Build, id)
    end
  end

  defp cached_build(id), do: Autogenesis.ReadScope.fetch({:build, id}, fn -> Repo.get(Build, id) end)

  @doc """
  Creates a build.

  ## Examples

      iex> create_build(%{field: value})
      {:ok, %Build{}}

      iex> create_build(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_build(attrs) do
    %Build{}
    |> Build.changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, build} = ok ->
        # Durable lifecycle fact — survives later deletion of the build row.
        Autogenesis.BuildEvents.record(build.id, build.owner_id, "created", %{})

        ok

      other ->
        other
    end
  end

  @doc """
  Updates a build.

  ## Examples

      iex> update_build(build, %{field: new_value})
      {:ok, %Build{}}

      iex> update_build(build, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_build(%Build{} = build, attrs) do
    build
    |> Build.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Write the build's declared subject model and/or its pending clarification
  question — the dedicated write path (Build.question_changeset), never reached
  by arbitrary client attrs. `%{pending_question: nil}` clears the question.
  """
  def update_build_question(%Build{} = build, attrs) do
    build
    |> Build.question_changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deletes a build.

  ## Examples

      iex> delete_build(build)
      {:ok, %Build{}}

      iex> delete_build(build)
      {:error, %Ecto.Changeset{}}

  """
  def delete_build(%Build{} = build) do
    # CALLS-PLAN §3.3: the Zoom meeting Mimi made for it goes too.
    Autogenesis.Calls.forget(build)

    # Before dropping the row, free any Cloudflare Stream videos this build
    # embedded — otherwise they'd keep billing forever with nothing pointing at
    # them. Best-effort + async so a slow/failed Stream call never blocks delete.
    cleanup_stream_videos(build)

    # …and the same for the uploaded pictures and files it held. Read BEFORE
    # the row goes (its collections, state and versions cascade with it).
    upload_keys = event_upload_keys(build)

    # Record the durable tombstone BEFORE the row (and its cascades) disappear —
    # deletion must not erase the fact that this build and its history existed.
    Autogenesis.BuildEvents.record(build.id, build.owner_id, "deleted", %{
      visibility: Map.get(build, :visibility) || "",
      had_slug: is_binary(Map.get(build, :slug)) and Map.get(build, :slug) != ""
    })

    Autogenesis.Funnel.track("build_deleted", %{user_id: build.owner_id, build_id: build.id})

    case Repo.delete(build) do
      {:ok, _} = ok ->
        # SCHEDULED, NOT SERVED-404: a fork or another event may show the same
        # file, and the reclaimer's reference check (after the grace, with this
        # event's rows gone) is what decides. Only unreferenced files go.
        Autogenesis.Uploads.mark_removed(upload_keys,
          build_id: build.id,
          reason: "event_deleted",
          blocks_serving: false,
          grace: Autogenesis.Uploads.event_delete_grace_seconds()
        )

        ok

      other ->
        other
    end
  end

  # Every upload key this event mentions: its page and saved versions, its
  # cover, its stored state and every collection row (the photo drop, a
  # page's gallery). Best-effort — a failure schedules nothing, which only
  # means files are kept.
  defp event_upload_keys(build) do
    id = build.id

    texts =
      [build.raw_code, Map.get(build, :cover_image)] ++
        Repo.all(from s in __MODULE__.Store, where: s.build_id == ^id, select: s.value) ++
        Repo.all(from cr in __MODULE__.CollectionRecord, where: cr.build_id == ^id, select: cr.data) ++
        Repo.all(from av in __MODULE__.AppVersion, where: av.build_id == ^id, select: av.raw_code)

    texts
    |> Enum.flat_map(&Autogenesis.Uploads.keys_in/1)
    |> Enum.uniq()
  rescue
    _ -> []
  end

  # Scan the build's AST + persisted state for Stream playback URLs, and delete
  # each video from Cloudflare.
  defp cleanup_stream_videos(build) do
    uids =
      [build.raw_code || "", Jason.encode!(__MODULE__.Store.get_raw(build.id, "app_state", %{}))]
      |> Enum.join(" ")
      |> then(&Regex.scan(~r|videodelivery\.net/([a-f0-9]{20,})|i, &1))
      |> Enum.map(fn [_, uid] -> uid end)
      |> Enum.uniq()

    for uid <- uids do
      Task.start(fn -> Autogenesis.Uploads.Stream.delete_video(uid) end)
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking build changes.

  ## Examples

      iex> change_build(build)
      %Ecto.Changeset{data: %Build{}}

  """
  def change_build(%Build{} = build, attrs \\ %{}) do
    Build.changeset(build, attrs)
  end

  alias Autogenesis.Sandbox.AppVersion

  @doc """
  Returns the list of app_versions.

  ## Examples

      iex> list_app_versions()
      [%AppVersion{}, ...]

  """
  def list_app_versions do
    Repo.all(AppVersion)
  end

  @doc """
  Gets a single app_version.

  Raises `Ecto.NoResultsError` if the App version does not exist.

  ## Examples

      iex> get_app_version!(123)
      %AppVersion{}

      iex> get_app_version!(456)
      ** (Ecto.NoResultsError)

  """
  def get_app_version!(id), do: Repo.get!(AppVersion, id)

  @doc """
  Creates a app_version.

  ## Examples

      iex> create_app_version(%{field: value})
      {:ok, %AppVersion{}}

      iex> create_app_version(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_app_version(attrs) do
    %AppVersion{}
    |> AppVersion.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Updates a app_version.

  ## Examples

      iex> update_app_version(app_version, %{field: new_value})
      {:ok, %AppVersion{}}

      iex> update_app_version(app_version, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_app_version(%AppVersion{} = app_version, attrs) do
    app_version
    |> AppVersion.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deletes a app_version.

  ## Examples

      iex> delete_app_version(app_version)
      {:ok, %AppVersion{}}

      iex> delete_app_version(app_version)
      {:error, %Ecto.Changeset{}}

  """
  def delete_app_version(%AppVersion{} = app_version) do
    Repo.delete(app_version)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking app_version changes.

  ## Examples

      iex> change_app_version(app_version)
      %Ecto.Changeset{data: %AppVersion{}}

  """
  def change_app_version(%AppVersion{} = app_version, attrs \\ %{}) do
    AppVersion.changeset(app_version, attrs)
  end

  def count_app_versions_for_build(build_id) do
    from(v in Autogenesis.Sandbox.AppVersion, where: v.build_id == ^build_id)
    |> Repo.aggregate(:count, :id)
  end

  def list_app_versions_for_build(build_id) do
    Repo.all(from v in AppVersion, where: v.build_id == ^build_id, order_by: [asc: v.version_number])
  end

   # ====================================================================
  # VISIBILITY TRANSITIONS
  # ====================================================================
 
  @doc """
  Change a build's visibility (3-rung ladder: private | link | public).

  Only the owner may call this (caller is expected to verify; we double-check
  here as a defense-in-depth measure).

  LADDER SEMANTICS: changing visibility NEVER writes membership. "private"
  means owner + allowlist (invitees/approved/claimed members stay — inviting
  is an action, not a mode); removing people is the explicit remove_member
  flow. The old going-private collaborator wipe is gone with the old "private
  means literally only the owner" world.

  People who only came BY THE LINK are the exception that is not written here
  (Sep 17 2026): their rows stay, but `admitted_member?/2` stops opening the
  door for them the moment the link does, and the host is asked what to do —
  `link_participants/1` is the question, `keep_link_participants/2` and the
  channel's remove are the answers. Open pages that are no longer admitted are
  closed by the `{:visibility_changed, build}` handler.

  Returns {:ok, build} or {:error, reason}.
  """
  # "public" is an old client's word for the link rung (ADDRESS-PLAN).
  def set_visibility(build_id, new_visibility, user_id, opts \\ [])

  def set_visibility(build_id, "public", user_id, opts), do: set_visibility(build_id, "link", user_id, opts)

  def set_visibility(build_id, new_visibility, user_id, opts)
      when new_visibility in ~w(private link domain) do
    build = get_build!(build_id)

    # TEAMS-PLAN §1: the domain rung names its domain. A host picks one of
    # their OWN (`DomainDoor.may_offer?/2`) – or keeps the one the event
    # already has, which a co-host without that address may leave in place.
    domain =
      if new_visibility == "domain" do
        case Keyword.get(opts, :domain) do
          d when is_binary(d) and d != "" -> d |> String.trim() |> String.downcase()
          _ -> build.door_domain
        end
      end

    cond do
      # Any host (owner ruling, Sep 16 2026: running who gets in is what a
      # co-host is for).
      not host?(build, user_id) ->
        {:error, "only a host can change who can get in"}

      new_visibility == "domain" and domain in [nil, ""] ->
        {:error, "Pick which school or workplace can get in."}

      new_visibility == "domain" and domain != build.door_domain and
          not Autogenesis.DomainDoor.may_offer?(user_id, domain) ->
        {:error, "You can only open it to a domain you have a confirmed address at."}

      build.visibility == new_visibility and (new_visibility != "domain" or domain == build.door_domain) ->
        # No-op, but still return the build so callers don't have to
        # special-case "no change."
        {:ok, build}

      true ->
        attrs = if new_visibility == "domain", do: %{visibility: new_visibility, door_domain: domain}, else: %{visibility: new_visibility}

        build
        |> Build.visibility_changeset(attrs)
        |> Repo.update()
        |> case do
          {:ok, updated} ->
            # PUBLIC-MEMORIES-PLAN: who can get in is half of what an unset
            # memory switch follows, so this can move a memory in or out of
            # public – recorded, and announced when it went public.
            Autogenesis.PublicMemories.changed(build, updated, user_id)
            # UX-AUDIT-6 H1: opened to the link while already on the public page.
            Autogenesis.HostAudience.maybe_tell_followers(updated)
            {:ok, updated}

          {:error, cs} ->
            {:error, {:changeset, cs}}
        end
    end
  end

  def set_visibility(_build_id, invalid, _user_id, _opts) do
    {:error, "invalid visibility: #{inspect(invalid)}"}
  end

  @doc """
  Set (or clear) a build's platform lifecycle — one of
  `Build.valid_lifecycles/0` ("dated" | "recurring" | "tbd") with its single
  parameter (ISO date / cadence string). The pipeline's write path after intake classification, the owner's
  explicit edit, and the DatePoll lock-in bridge (a "tbd" page upgrading to
  "dated" — the ONLY sanctioned path from generated-page interaction to the
  lifecycle field, and it still runs through this owner-authorized function,
  never through generated AST logic). `nil` lifecycle unclassifies.
  Best-effort callers should not crash a build over a lifecycle write:
  returns {:ok, build} | {:error, term}.
  """
  def set_lifecycle(build_id, lifecycle, param \\ nil, opts \\ []) do
    build = get_build!(build_id)

    # MULTIDAY-PLAN §1: `last_day:` declares the span in the same write (a
    # create declaring "Several days", a DatePoll locking in a weekend). With
    # none given the stored end is left for the changeset to judge – kept
    # while it still lands after the new first day, cleared otherwise.
    attrs =
      case Keyword.fetch(opts, :last_day) do
        {:ok, last} -> %{lifecycle: lifecycle, lifecycle_param: param, lifecycle_end: last}
        :error -> %{lifecycle: lifecycle, lifecycle_param: param}
      end

    # ROUND-DAY-PLAN: who picks a day that is not fixed, in the same write
    # as the shape that leaves it open.
    attrs =
      case Keyword.fetch(opts, :day_by) do
        {:ok, v} when v in ["guests", "host", nil] -> Map.put(attrs, :day_by, v)
        _ -> attrs
      end

    build
    |> Build.lifecycle_changeset(attrs)
    |> Repo.update()
    |> case do
      # ANNOUNCE-PLAN §1: the THIRD writer of the date, and the one the first
      # pass missed. Intake classifying a brand new page reaches this, which is
      # harmless (no audience yet, so no watermark is taken) — but so does
      # DatePoll lock-in, and a host can lock a date in, tell everyone, and
      # then lock a DIFFERENT one in. Without this the second lock-in changed
      # the date silently and left no desk row either, because nothing had
      # recorded that anything was owed.
      # UX-AUDIT-6 H1: a listed event that just got its date is on the
      # public page now – followers hear.
      {:ok, updated} ->
        # ASKING-PLAN: a date that was being voted on is settled – the asks
        # stop asking for the vote and start the RSVP's runway from today.
        if build.lifecycle == "tbd" and updated.lifecycle in ["dated", "recurring"],
          do: Autogenesis.AutoChase.mark_since(updated.id, Autogenesis.Occurrence.event_today(updated))

        # A copy made with Run it again invites the people it brought along
        # once it has a day (`Reuse.release_invites/1`).
        Autogenesis.Reuse.release_invites(updated)

        {:ok, updated} |> announce_change(build) |> Autogenesis.HostAudience.maybe_tell_followers()

      {:error, cs} ->
        {:error, {:changeset, cs}}
    end
  rescue
    e -> {:error, e}
  end

  @doc """
  ROUND-DAY-PLAN: WHO PICKS THE DAY – "guests" (a vote) or "host" (announced)
  – on an event whose day is not fixed. The row's shape is left exactly as it
  is; the page follows through `GroupPicks.sync/3`, which the caller runs.
  """
  def set_day_by(build_id, value) when value in ["guests", "host"] do
    build = get_build!(build_id)

    build
    |> Build.lifecycle_changeset(%{lifecycle: build.lifecycle, lifecycle_param: build.lifecycle_param, day_by: value})
    |> Repo.update()
    |> case do
      {:ok, updated} -> {:ok, updated}
      {:error, cs} -> {:error, {:changeset, cs}}
    end
  rescue
    e -> {:error, e}
  end

  def set_day_by(_build_id, _value), do: {:error, :invalid}

  @doc """
  What `Autogenesis.IdeasPass` read out of a new event. The map is already
  normalized there; this is storage.
  """
  def set_ideas(build_id, ideas) when is_integer(build_id) and is_map(ideas) do
    build_id
    |> get_build!()
    |> Build.ideas_changeset(%{ideas: ideas})
    |> Repo.update()
  rescue
    e -> {:error, e}
  end

  def set_ideas(_build_id, _ideas), do: {:error, :invalid}

  @doc """
  ROUNDS-PLAN §1: the host's declared NEXT occurrence of a recurring event
  (nil clears it and the cadence's projection takes over). Same guarded
  path as the lifecycle itself; a non-recurring event never keeps one.

  Deliberately NOT hooked to `Autogenesis.Announce` (ANNOUNCE-PLAN §1),
  unlike the three writers a host reaches. Its only caller is the sweeper's
  rollover clearing a spent override, which is the cadence doing exactly what
  it said it would do — announcing that would tell a book club every month
  that book club is still monthly. A host MOVING the next one goes through
  `set_when/2`, which is hooked.
  """
  def set_next_date(build_id, date) do
    build = get_build!(build_id)

    build
    |> Build.lifecycle_changeset(%{lifecycle: build.lifecycle, lifecycle_param: build.lifecycle_param, next_date: date})
    |> Repo.update()
    |> case do
      {:ok, updated} -> {:ok, updated}
      {:error, cs} -> {:error, {:changeset, cs}}
    end
  rescue
    e -> {:error, e}
  end

  @doc """
  ROUNDS-PLAN §1: the host's "when" edit from platform chrome. For a dated
  event `date` moves the date; for a recurring one `cadence` and/or
  `next_date` (the moved next occurrence; "" clears it). Anything else is
  refused — the time SHAPE itself is not changed here (that is the create
  contract's decision; a tbd page upgrades only through lock-in).
  """
  def set_when(build_id, attrs) when is_map(attrs) do
    build = get_build!(build_id)
    changes = when_changes(build, attrs)

    if changes == %{} do
      {:error, :nothing_to_change}
    else
      build
      |> Build.lifecycle_changeset(changes)
      |> Repo.update()
      |> case do
        {:ok, updated} -> announce_change({:ok, updated}, build)
        {:error, cs} -> {:error, {:changeset, cs}}
      end
    end
  rescue
    e -> {:error, e}
  end

  @doc """
  What `set_when/2` would write, WITHOUT writing it – `%{}` when the edit has
  nothing to change for this kind of event. ONE-PANEL-PLAN §4: the host's
  own screen draws a date staged for Save from this, so the page they are
  editing and the write Save makes cannot come to disagree.
  """
  def when_changes(build, attrs) when is_map(attrs) do
    case build.lifecycle do
      # MULTIDAY-PLAN §1: a dated event's last day rides the same edit.
      # "ends_on" sets it ("" makes it one day again); a moved first day
      # with no "ends_on" CARRIES the end along, so the trip keeps its
      # length instead of collapsing to one day or ending before it starts.
      "dated" ->
        date = attrs["date"]
        moved? = is_binary(date) and date != ""
        first = if moved?, do: date, else: build.lifecycle_param

        cond do
          Map.has_key?(attrs, "ends_on") ->
            %{lifecycle: "dated", lifecycle_param: first, lifecycle_end: attrs["ends_on"]}

          moved? ->
            %{lifecycle: "dated", lifecycle_param: date, lifecycle_end: Autogenesis.Occurrence.carried_end(build, date)}

          true ->
            %{}
        end

      "recurring" ->
        %{lifecycle: "recurring", lifecycle_param: build.lifecycle_param}
        |> then(fn m ->
          case attrs["cadence"] do
            c when is_binary(c) and c != "" -> Map.put(m, :lifecycle_param, c)
            _ -> m
          end
        end)
        |> then(fn m ->
          if Map.has_key?(attrs, "next_date"), do: Map.put(m, :next_date, attrs["next_date"]), else: m
        end)
        # SERIES-END §1: the last day of the repeat. "" clears it and the
        # series runs on, which is what every recurring event does today.
        |> then(fn m ->
          if Map.has_key?(attrs, "ends_on"), do: Map.put(m, :lifecycle_end, attrs["ends_on"]), else: m
        end)

      # A `goal` CLAUSE WAS HERE, writing the drive's optional deadline into
      # lifecycle_param (UX-AUDIT-9, Sep 20 2026). The half worth keeping is
      # the split it describes, which is unchanged and is what lets a
      # fundraiser be an ordinary dated event: the TARGET is `outcome_target`
      # (what Outcome measures against, and what the page's `goal_target`
      # key mirrors), the TIME is the event's own day. Two facts, two homes,
      # neither of them a shape.

      _ ->
        %{}
    end
  end

  @doc """
  Owner-only: claim, change or (with "") remove the event's CUSTOM ADDRESS
  (<slug>.mimi.example). An address on any rung, never a rung of its own.
  Returns {:ok, build} or {:error, message}. Uniqueness/format/reserved are
  enforced by Build.slug_changeset (+ the DB unique index).
  """
  def set_slug(build_id, slug, user_id) do
    build = get_build!(build_id)

    cleared? = slug in [nil, ""]

    cond do
      build.owner_id != user_id ->
        {:error, "Only the host can change the custom address."}

      # PUBLIC-MEMORIES-PLAN: a memory lives at its host's path, which never
      # breaks; custom addresses are for events still to come, and go back
      # to everybody once one is over.
      not cleared? and Autogenesis.Memberships.happened?(build) ->
        {:error, "This event has happened – it keeps its own address, and custom ones are for events still to come."}

      # A name released by an event that became a memory still reaches that
      # event for a while, so nobody else may claim it yet.
      not cleared? and is_binary(slug) and not Autogenesis.PublicMemories.claimable?(slug, build.id) ->
        {:error, "That address was just used by another event – try a different one, or again in a few weeks."}

      true ->
        write_slug(build, slug)
    end
  end

  defp write_slug(build, slug) do
    build
    |> Build.slug_changeset(%{slug: slug})
    |> Repo.update()
    |> case do
      {:ok, updated} ->
        {:ok, updated}

      {:error, changeset} ->
        {:error, slug_error_message(changeset)}
    end
  end

  @doc "Fetch a build by its slug (nil if none). Used to resolve subdomains."
  def get_build_by_slug(slug) when is_binary(slug) and slug != "" do
    Repo.get_by(Build, slug: slug |> String.trim() |> String.downcase())
  end

  @doc """
  Fetch a build by its share token (nil if none) — resolves /e/<token> links.
  The token is an unguessable bearer key (unique-indexed), so a hit implies
  the caller was handed the link; the channel join still enforces the tier
  table (auth floor, visibility) on top.
  """
  def get_build_by_token(token) when is_binary(token) and token != "" do
    Repo.get_by(Build, share_token: String.trim(token))
  end

  def get_build_by_token(_), do: nil

  def get_build_by_slug(_), do: nil

  @doc """
  The owner's OTHER UPCOMING events they SHOW PEOPLE, soonest first, for the
  `owner_events` live topic — a host running more than one occasion putting
  "what else I'm running" on an event page.

  Anyone-with-the-link events the host shows to friends or friends of friends
  (ADDRESS-PLAN: this was the public rung's, and showing is `share_with`'s
  job). "People I pick" is excluded — naming three people is not putting it in
  front of every guest of another event. The calling event is excluded. Like
  the topic it serves, this can never widen access: every row is an event
  anyone with its address could already open. It carries NO records — a title, an icon, a date
  and a link — which is the line between a public listing and the cross-event
  data sourcing the platform does not do.

  Only events with a NEXT DATE are returned. An undated or still-being-voted-on
  event has nothing to advertise yet, and `Occurrence.next/2` already returns
  nil for those; cancelled and finished series drop out for the same reason.
  """
  def list_owner_upcoming_events(owner_id, opts \\ []) when is_integer(owner_id) do
    exclude = Keyword.get(opts, :exclude_build_id)

    # TEAMS-PLAN §2: `owner_id` is the HOST – a team lists the team's events,
    # a person their own.
    query =
      from(b in Build,
        where:
          b.visibility == "link" and
            b.share_with in ^Build.shown_to_friends() and
            is_nil(b.cancelled_at),
        order_by: [desc: b.updated_at],
        limit: 60
      )
      |> Autogenesis.Teams.hosted_by(owner_id)

    query = if is_integer(exclude), do: from(b in query, where: b.id != ^exclude), else: query
    # One host: their handle once, not once per row.
    handle = Autogenesis.Addresses.handle_for(owner_id)
    # A dated event keeps its date after it has happened (`Occurrence.next/2`
    # is the date, not the next one), so "upcoming" is asked here: today or
    # later. Found by PUBLIC-PAGE-PLAN's tests – a past party was still being
    # offered as "what else I'm running".
    today = Date.to_iso8601(Date.utc_today())

    query
    |> Repo.all()
    |> Enum.reject(&Autogenesis.Occurrence.ended?/1)
    |> Enum.flat_map(fn b ->
      case Autogenesis.Occurrence.next_iso(b) do
        iso when is_binary(iso) and iso >= today ->
          [
            %{
              "id" => to_string(b.id),
              "title" => b.title || "Untitled event",
              "icon" => b.icon || "",
              "url" => Autogenesis.Addresses.url_for(b, handle),
              # ISO so the page formats it with the pipe (| date:medium) in the
              # viewer's own locale, exactly like every other date it binds.
              "date" => iso,
              # The cadence line ("Weekly - Thu"), nil on anything but recurring.
              "label" => Autogenesis.Occurrence.label(b)
            }
          ]

        _ ->
          []
      end
    end)
    |> Enum.sort_by(& &1["date"])
    |> Enum.take(12)
  end

  @doc """
  THE HOST'S PUBLIC EVENTS (PUBLIC-PAGE-PLAN), soonest first: the upcoming
  anyone-with-the-link events the host put on their public page
  (`share_with` "everyone"). What `mimi.example/<handle>` and the
  all-events website embed draw. Builds, not rows – those surfaces draw the
  card, the details and the pulse.

  Same floor as `list_owner_upcoming_events/2`: never cancelled, never
  finished, and only with a NEXT DATE – an undated event has nothing to put
  on somebody's website yet. Every row is an event anyone with its address
  could already open, so this can never widen access; `everyone` is the
  host saying strangers may be SHOWN it.
  """
  def list_public_events(owner_id, limit \\ 24) when is_integer(owner_id) do
    # TEAMS-PLAN §2: `owner_id` is the HOST – a team's page lists the team's
    # events, a person's page their own and never their teams'.
    from(b in Build,
      where:
        b.visibility == "link" and b.share_with == "everyone" and
          is_nil(b.cancelled_at),
      order_by: [desc: b.updated_at],
      limit: 100
    )
    |> Autogenesis.Teams.hosted_by(owner_id)
    |> Repo.all()
    |> Enum.reject(&Autogenesis.Occurrence.ended?/1)
    |> Enum.flat_map(fn b ->
      # Today or later: a dated event keeps its date after it happens.
      case Autogenesis.Occurrence.next_iso(b) do
        iso when is_binary(iso) -> if iso >= Date.to_iso8601(Date.utc_today()), do: [{iso, b}], else: []
        _ -> []
      end
    end)
    |> Enum.sort_by(fn {iso, b} -> {iso, b.id} end)
    |> Enum.take(limit)
    |> Enum.map(&elem(&1, 1))
  end

  defp slug_error_message(%Ecto.Changeset{errors: errors}) do
    case Keyword.get(errors, :slug) do
      {msg, _opts} when is_binary(msg) ->
        # unique_constraint surfaces as "has already been taken".
        if String.contains?(msg, "taken"), do: "That address is already taken.", else: msg

      _ ->
        "Invalid link."
    end
  end

  @doc """
  Count of collaborators for a single build. Cheap utility used by the
  channel serializer when sending build payloads to the client.
  """
  def collaborator_count(build_id) do
    from(c in Collaborator, where: c.build_id == ^build_id, select: count(c.id))
    |> Repo.one()
    |> Kernel.||(0)
  end

  @doc """
  Batch version of `collaborator_count/1`: ONE grouped query for a list of
  build_ids, returning a %{build_id => count} map. Used by the list serializer
  to avoid the N+1 of counting collaborators per build (the count flood in the
  logs). Build ids with zero collaborators are simply absent — callers default
  to 0.
  """
  def collaborator_counts([]), do: %{}

  def collaborator_counts(build_ids) when is_list(build_ids) do
    from(c in Collaborator,
      where: c.build_id in ^build_ids,
      group_by: c.build_id,
      select: {c.build_id, count(c.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Batch AUDIENCE size for a list of build ids — the account half of the
  roster, which is `audience_user_ids/1`'s own definition (owner + every
  collaborator, de-duplicated) counted in one grouped query.

  It is NOT `collaborator_counts/1` plus one. That would be right only while
  the owner holds no Collaborator row of their own, and `audience_user_ids/1`
  runs `Enum.uniq/1` over exactly that possibility — so the shortcut counts a
  host twice on any build where it happens, and the home rail's "N to answer"
  is then permanently one too high with nobody able to say why.

  So: DISTINCT collaborators who are not the owner, plus the owner. Ids with
  no collaborators are absent; a caller defaults them to 1 (the owner alone)
  only when the build really has an owner, which is why this returns the
  counted map and leaves that judgement to the caller.
  """
  def audience_counts([]), do: %{}

  def audience_counts(build_ids) when is_list(build_ids) do
    from(c in Collaborator,
      join: b in Build,
      on: b.id == c.build_id,
      where: c.build_id in ^build_ids and c.user_id != b.owner_id,
      group_by: c.build_id,
      select: {c.build_id, count(c.user_id, :distinct)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Public builds owned by the given user's accepted friends.
  
  This is the data behind the "Friends' Apps" section on home_screen.
  
  Excludes:
    - the user's own builds (they're in Your Apps)
    - builds the user is already collaborating on (those are in Shared
      With You — keeping each feed mentally distinct)
  
  Ordered by owner_id (groups apps from the same friend), then
  updated_at desc. No pagination yet; we expect friend-app counts to be
  in the dozens, not thousands.
  """
  def list_friends_public_builds(user_id) do
    # Subquery: ids of the user's accepted friends. We don't care about
    # direction — friendship is symmetric once accepted.
    friend_ids =
      from(f in Autogenesis.Social.Friend,
        where: f.status == "accepted",
        where: f.from_user_id == ^user_id or f.to_user_id == ^user_id,
        select:
          fragment(
            "CASE WHEN ? = ? THEN ? ELSE ? END",
            f.from_user_id,
            ^user_id,
            f.to_user_id,
            f.from_user_id
          )
      )
  
    # Subquery: builds the user is already a collaborator on (excluded
    # because they live in Shared With You).
    already_joined =
      from(c in Collaborator,
        where: c.user_id == ^user_id,
        select: c.build_id
      )
  
    from(b in Build,
      where:
        b.visibility == "link" and b.share_with in ^Build.shown_to_friends() and
          b.owner_id in subquery(friend_ids) and
          b.id not in subquery(already_joined),
      order_by: [asc: b.owner_id, desc: b.updated_at],
      select: b
    )
    |> Repo.all()
  end
 
  @doc """
  EVENTS FROM PEOPLE YOU KNOW — the home rail's events from friends, keyed
  on TIME. Upcoming dated/recurring builds by the user's friends the friend
  chose to show (`share_with` friends/mutuals on a link build — the token in
  the card is the way in), plus builds by
  MUTUALS that are `share_with` mutuals, plus (OCCASION-PLAN §3) builds
  whose host named this person outright in `open_to_ids`, friendship or
  not. Never the user's own, never one they already hold, never a wrapped
  date. Returns `[%{build, via, through}]` soonest first, where `via` is
  "friend" | "mutual" | "open_to" and `through` = the friend ids a mutual is
  reached by.
  """
  def list_friends_events(user_id, today \\ Date.utc_today(), limit \\ 40) when is_integer(user_id) do
    friends = Autogenesis.Social.friend_ids(user_id)
    mutuals = Autogenesis.Social.mutuals(user_id)
    mutual_ids = Map.keys(mutuals)

    # NOTE the shape of this early return: it is only allowed to skip the work
    # when there is no OTHER way an event could reach this rail. `open_to`
    # (OCCASION-PLAN §3) is exactly such a way — the person named may be a
    # stranger to the host — so it is asked separately below rather than
    # folded into a friends-only guard.
    base = upcoming_elsewhere(user_id, today)

    from_friends =
      if friends == [] do
        []
      else
        from(b in base,
          where: b.owner_id in ^friends,
          where: b.share_with in ^Build.shown_to_friends()
        )
        |> Repo.all()
        |> Enum.map(&%{build: &1, via: "friend", through: []})
      end

    from_mutuals =
      if mutual_ids == [] do
        []
      else
        from(b in base, where: b.owner_id in ^mutual_ids, where: b.share_with in ^Build.shown_to_mutuals())
        |> Repo.all()
        |> Enum.map(&%{build: &1, via: "mutual", through: Map.get(mutuals, &1.owner_id, [])})
      end

    (from_friends ++ from_mutuals ++ open_to_events(user_id, base))
    |> Enum.map(fn e -> Map.put(e, :next, next_date(e.build, today)) end)
    |> Enum.reject(&is_nil(&1.next))
    |> Enum.sort_by(& &1.next, Date)
    |> Enum.take(limit)
  end

  # Everything upcoming that this person could be shown but does not already
  # hold. Extracted from the body above because OCCASION-PLAN §3 gave the rail
  # a THIRD source, and the old shape guarded the whole query behind "has this
  # person any friends" — which was true of every source it had at the time,
  # and false of `open_to`: the person named on an event may be a stranger to
  # the host.
  defp upcoming_elsewhere(user_id, today) do
    already = from(c in Collaborator, where: c.user_id == ^user_id, select: c.build_id)
    iso = Date.to_iso8601(today)

    from(b in Build,
      where: b.lifecycle in ["dated", "recurring"],
      where: b.visibility == "link",
      where: b.id not in subquery(already),
      where: b.owner_id != ^user_id,
      where: b.lifecycle == "recurring" or b.lifecycle_param >= ^iso
    )
  end

  # OCCASION-PLAN §3: events whose host named THIS PERSON in `open_to_ids`.
  # No friendship is required and none is implied — being shown a thing is
  # not being asked to it, which is why this is `share_with`, not an invite.
  defp open_to_events(user_id, base) do
    from(b in base, where: b.share_with == "people", where: ^user_id in b.open_to_ids)
    |> Repo.all()
    |> Enum.map(&%{build: &1, via: "open_to", through: []})
  rescue
    _ -> []
  end

  defp next_date(%Build{lifecycle: "dated", lifecycle_param: p}, _today) when is_binary(p) do
    case Date.from_iso8601(String.slice(p, 0, 10)) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp next_date(%Build{lifecycle: "recurring", lifecycle_param: p} = build, today) when is_binary(p) do
    Autogenesis.Occurrence.next(build, today)
  rescue
    _ -> nil
  end

  defp next_date(_, _), do: nil

  # ====================================================================
  # COLLABORATORS
  # ====================================================================
 
  @doc """
  List all users who can dispatch actions on a build:
    - The owner
    - All accepted collaborators
  
  Returns `[%User{}]` with full user records (id, username, email, etc.).
  
  For public builds: this returns owner + explicit collaborators only,
  NOT every authenticated user. The public visibility allows anonymous
  viewers but only the owner + collaborators have user_activity context.
  """
  def list_collaborator_users(build_id) when is_integer(build_id) do
    build = get_build!(build_id)
  
    collaborators =
      from(c in Collaborator,
        where: c.build_id == ^build_id,
        join: u in Autogenesis.Accounts.User, on: u.id == c.user_id,
        select: u
      )
      |> Repo.all()
  
    # Through Accounts so an open ReadScope (the desk) answers it from cache.
    owner = Autogenesis.Accounts.get_user!(build.owner_id)
  
    # Dedup in case owner is also listed as a collaborator (shouldn't happen
    # but defensive).
    ([owner | collaborators]
    |> Enum.uniq_by(& &1.id))
  end
 
  @doc """
  Fetch a build, returning nil instead of raising. Pair with get_build! when
  you need the strict version. Public: DataResolver (app_data same-owner
  check) and AppDataValidator read builds through this.
  """
  def get_build(id) when is_integer(id) do
    Repo.get(Build, id)
  rescue
    Ecto.NoResultsError -> nil
  end

  def get_build(_), do: nil
 
  # ====================================================================
  # FORK
  # ====================================================================
 
  @doc """
  Fork a build. Creates a new build owned by `forker_user_id`, copying:
    - prompt, raw_code, title, icon
 
  Resets:
    - visibility -> "private" (forks always start private)
    - title -> "Fork of <original_title>"
 
  Does NOT copy: collaborators, app_versions, build_stores/app_state,
  notification_rules, dispatch_events. Forker starts with a clean slate.
 
  Owner or collaborator may fork. (A public viewer could, until the public
  rung folded into link: an id alone must not copy an event.)
 
  Returns {:ok, new_build} or {:error, reason}.
  """
  def fork_build(build_id, forker_user_id) do
    case get_build(build_id) do
      nil ->
        {:error, "Build not found"}
 
      original ->
        if can_read?(original, forker_user_id) do
          attrs = %{
            "prompt" => original.prompt,
            "raw_code" => original.raw_code,
            "title" => fork_title(original.title),
            "icon" => original.icon,
            "owner_id" => forker_user_id
            # visibility intentionally omitted — defaults to "private" on insert
          }
 
          %Build{}
          |> Build.changeset(attrs)
          |> Repo.insert()
        else
          {:error, "You don't have access to fork this build"}
        end
    end
  end

  @doc """
  Clone a template into a new Build owned by the caller.
  
  The new build:
    - Starts as PRIVATE (template gallery doesn't pre-share anything).
    - Uses the template's title and icon as defaults.
    - Sets `prompt` to the template's description so the user can later
      see what they started with.
    - Sets `raw_code` to the template's AST.
  
  Returns {:ok, build} on success, {:error, reason} otherwise.
  
  This is distinct from fork_build because:
    - There's no source build_id (templates aren't Builds).
    - No authorization needed (templates are public to all logged-in users).
    - We don't prefix the title with "Fork of".
  """
  def clone_template_to_build(template, user_id, user_context \\ %{}, opts \\ [])
      when is_map(template) do
    # Templates carry a one-token "vibe" (not a concrete theme) — expand it to
    # the preset's full theme before persisting, exactly like the generation
    # pipeline does. A legacy template with a concrete theme passes through
    # untouched (expand_ast never rewrites an existing theme outside :generate).
    #
    # Then localize: fill device coords + reverse-geocoded city into
    # location-dependent fetch params (weather lat/lon/name, local-news
    # "location" markers). No-op when the template has no such actions or the
    # client provided no location.
    # materialize_ast = vibe expansion + content hoisting (tap-to-edit parity
    # with generated apps) + nid stamping (block ops need identity). Clones
    # used to get only the vibe expansion — nothing on them was editable.
    title = Keyword.get(opts, :title) || template["title"]

    localized_ast =
      template["ast"]
      |> Autogenesis.Templates.materialize_ast()
      |> Autogenesis.Builds.inject_location(user_context)
      # The page opens on the event's name, not the template's sample words.
      |> Autogenesis.Headline.adopt(title)
      # ...and not on the template's made-up places and people.
      |> Autogenesis.Templates.clear_samples(template["samples"])

    ast_json =
      case Jason.encode(localized_ast) do
        {:ok, json} -> json
        {:error, _} -> nil
      end
  
    cond do
      is_nil(ast_json) ->
        {:error, "Template AST could not be serialized"}
  
      is_nil(user_id) ->
        {:error, "Authentication required"}
  
      true ->
        # THE NAME THE HOST TYPED, at the insert rather than as a rename after
        # it. Every clone of the bake sale used to land called "Bake Sale" —
        # on the rail, on the share card, in the .ics and in the subject line
        # of every email about it. Stamped here so it is right from the first
        # paint and leaves no rename in the event's own history.
        attrs = %{
          "prompt" => template["description"] || template["title"],
          "raw_code" => ast_json,
          "title" => title,
          "icon" => template["icon"] || "✨",
          "owner_id" => user_id
        }
  
        changeset =
          %Build{}
          |> Build.changeset(attrs)
          |> Build.motif_changeset(Autogenesis.Templates.artwork_attrs(template))

        case Repo.insert(changeset) do
          {:ok, new_build} ->
            Autogenesis.Builds.sync_schedules(new_build.id, ast_json)
            Autogenesis.Headline.own(new_build.id, title)

            {:ok, carry_template_shape(template, new_build)}

          error ->
            error
        end
    end
  end

  # A GALLERY CLONE USED TO LAND SHAPELESS. The insert above writes prompt,
  # raw_code, title, icon and owner — so a cloned template had no ARCHETYPE
  # and no LIFECYCLE, and `Archetype.for_build/1` falls back to
  # `from_lifecycle(nil)`, which is nil. Its own comment names the cost of
  # that: no expectations, no shape rules, and a desk that suppresses every
  # watcher. Every one of the 83 templates was landing that way.
  #
  # Both facts are DECLARED, never inferred from the tree:
  #
  #   * ARCHETYPE — the template's `category`, which SKELETON §2 made the
  #     archetype and `Templates` already validates against
  #     `Build.valid_archetypes/0`. Nothing new to write down.
  #
  #   * LIFECYCLE — a new optional envelope key, and deliberately restricted
  #     to the two shapes that take NO PARAMETER. A template cannot know a
  #     date or a cadence, and `recurring` without one leaves `Occurrence`
  #     with nothing to project — worse than staying unclassified. So a
  #     date-poll page may declare `tbd` (settling the date IS its first job)
  #     and everything else stays silent.
  #
  #     THE SILENCE IS NO LONGER NOTHING. "Staying unclassified" was never the
  #     only alternative to a cadence-less recurring, and it cost all 83
  #     exemplars without the key their shape. `template_shape/2` below now
  #     falls back to the occasion — `Archetype.lifecycle/1` on the category
  #     that was already being carried — and settles it the same way the
  #     create sheet does. The envelope key is unchanged and still wins.
  #
  # Best-effort on both: a clone is never worth failing over a platform fact,
  # and each goes through its own column's ONE writer.
  #   * CHANNEL — VIRTUAL-PLAN §3.2, and the newest of the three. Where the
  #     ATTENDEES are, which shape cannot tell you: `details_row` already
  #     gates the place question on the occasion's shape, so the drives and
  #     the logs stopped nagging — but a distributed GATHERING is a gathering
  #     by every test the platform had, and a remote book club was still
  #     being asked for a street it will never have. Declared by the exemplar,
  #     absent on the 73 that mean in_person.
  # `recurring` joined these Sep 17 2026 — see the compile-time check in
  # `Templates`, which refuses it without a valid Cadence. The grammar is
  # date-free, so a template CAN state its rhythm; only a date was ever the
  # thing it could not know.
  # `ongoing` was still listed here long after the shape left
  # `Build.valid_lifecycles/0` (AFTER-PLAN, Sep 17 2026), so a template
  # declaring it passed this gate and was then refused by the changeset.
  # Dropped with `goal`'s removal (UX-AUDIT-9, Sep 20 2026) for the same
  # reason the intake archetype list was: a hand-kept copy of a vocabulary
  # drifts, and the drift is silent.
  @template_lifecycles ~w(tbd recurring)

  defp carry_template_shape(template, build) do
    # ARCHETYPE and CHANNEL are both `set_event_details` columns, so they ride
    # ONE write rather than two — a second call is a second watermark bump and
    # a second chance to half-apply a declaration.
    #   * OUTCOME_KIND — a new optional envelope key (UX-AUDIT-9, Sep 20
    #     2026), and the thing that lets a fundraiser stop being a SHAPE.
    #     Until now no template declared one and none could: the kind came
    #     entirely from `Outcome.default_for(archetype)`, so a fundraiser got
    #     "amount" only by being a `drive`. With `drive` gone that inference
    #     is gone with it, and without this key every re-homed fundraiser
    #     would have quietly become "ready" — no money floor, no progress, no
    #     target. The kind is what DONE looks like and the occasion's shape
    #     was never a reliable guide to it anyway: a dinner that only runs if
    #     thirty commit is a `gathering` with a headcount outcome, and it
    #     could not say so either.
    declared =
      [
        {"archetype", template["category"], Build.valid_archetypes()},
        {"channel", template["channel"], Build.channels()},
        {"outcome_kind", template["outcome_kind"], Build.valid_outcome_kinds()}
      ]
      |> Enum.filter(fn {_key, value, allowed} -> is_binary(value) and value in allowed end)
      |> Map.new(fn {key, value, _allowed} -> {key, value} end)

    build =
      if map_size(declared) > 0 do
        case set_event_details(build.id, declared) do
          {:ok, updated} -> updated
          _ -> build
        end
      else
        build
      end

    case template_shape(template, Map.get(declared, "archetype")) do
      {lifecycle, param} ->
        case set_lifecycle(build.id, lifecycle, param) do
          {:ok, updated} -> updated
          _ -> build
        end

      nil ->
        build
    end
  rescue
    _ -> build
  end

  # THE TIME SHAPE A CLONE LANDS WITH, from the envelope first and the
  # OCCASION second.
  #
  # The envelope's own key stays restricted to the two shapes that need no
  # parameter, which is right and unchanged: a file on disk cannot know a day
  # or a cadence, so those are the only two it can state outright.
  #
  # What it could not say before is the half it DOES know. Every template
  # declares its `category`, `Archetype.lifecycle/1` maps that to the time
  # shape it implies, and that function's own doc has said what to do with it
  # since it was written: "the gallery already knows a book club repeats and a
  # date poll is waiting on a vote, without one new declaration anywhere. The
  # clone's details step states that shape and asks only for its PARAMETER,
  # which is the half a host supplies." Nothing read it. All 83 exemplars
  # without the key landed shapeless — no archetype expectations, no shape
  # rules, and a desk that suppressed every watcher — and on the rail a
  # shapeless event has no date to be placed by, so it docked under TODAY
  # beside the standing pages.
  #
  # Through `settle_declaration/2` like the other door, so the one shape that
  # cannot be written without its parameter converts the same way in both
  # places rather than being remembered twice.
  #
  # A host who answers the details step overwrites all of this a moment later
  # (`apply_creation_declarations` runs second for exactly that reason); this
  # is what a SKIPPED details step now leaves behind instead of nothing.
  defp template_shape(template, archetype) do
    case template["lifecycle"] do
      l when is_binary(l) ->
        # The param was DISCARDED here, which is the other half of the bug the
        # allowlist described: even a template that carried a cadence would
        # have landed without it, and `settle_declaration` would have knocked
        # it straight back down to `tbd`. `Templates` has already refused to
        # compile a recurring template without a valid cadence, so what arrives
        # here is either a shape that needs no param or one that has a good one.
        if l in @template_lifecycles,
          do: Build.settle_declaration(l, template["lifecycle_param"]),
          else: nil

      _ ->
        case Autogenesis.Archetype.lifecycle(archetype) do
          l when is_binary(l) -> Build.settle_declaration(l, nil)
          _ -> nil
        end
    end
  end

  # A user can read a build by id if they own it or are a collaborator. (Not
  # "anyone on a link event": ids count up, addresses are the way in.)
  # A place that came by the link reads only while the link is open.
  defp can_read?(build, user_id) do
    build.owner_id == user_id or
      admitted_member?(build, user_id)
  end
 
  defp fork_title(nil), do: "Fork of Untitled App"
  defp fork_title(""), do: "Fork of Untitled App"
  defp fork_title(t), do: "Fork of #{t}"
 
  # ====================================================================
  # DISPATCH EVENT LOG
  # ====================================================================
 
  @doc """
  Log a single dispatch event for non-private builds. Called from
  BuildChannel.handle_in("dispatch_action", ...) AFTER successful execution.

  No-op for private builds — hybrid design avoids the write cost.

  Fire-and-forget: returns :ok regardless of insert success. We don't want
  a dispatch event log failure to break the user's action.

  Payload normalization: the underlying schema requires a map. If the
  caller hands us a scalar (string, number, list, etc.), we wrap it
  under {"value" => ...} so the schema accepts it. Readers can detect
  this by checking for a sole "value" key.
  """
  def log_dispatch_event(build_id, actor, action_id, payload \\ %{})

  def log_dispatch_event(build_id, user_id, action_id, payload)
      when is_integer(build_id) and is_integer(user_id) and is_binary(action_id) do
    insert_dispatch_event(%{build_id: build_id, user_id: user_id}, action_id, payload)
  end

  # EVENTS PIVOT: a GUEST actor — `{:guest, participant_token, name}`. Only
  # named participants are recorded (a nameless visitor has nothing an alert
  # could name); the name rides the row so the user_activity provider can
  # show it and a "when Sam RSVPs" rule can match it.
  def log_dispatch_event(build_id, {:guest, token, name}, action_id, payload)
      when is_integer(build_id) and is_binary(token) and is_binary(name) and is_binary(action_id) do
    if String.trim(name) == "" do
      :ok
    else
      insert_dispatch_event(
        %{build_id: build_id, actor_token: token, actor_name: String.trim(name)},
        action_id,
        payload
      )
    end
  end

  def log_dispatch_event(_build_id, _actor, _action_id, _payload), do: :ok

  defp insert_dispatch_event(actor_attrs, action_id, payload) do
    normalized_payload =
      case payload do
        nil -> %{}
        m when is_map(m) -> m
        other -> %{"value" => other}
      end
  
    attrs =
      Map.merge(actor_attrs, %{
        action_id: action_id,
        payload: normalized_payload,
        inserted_at: DateTime.utc_now()
      })
  
    case %Autogenesis.Sandbox.DispatchEvent{}
        |> Autogenesis.Sandbox.DispatchEvent.changeset(attrs)
        |> Repo.insert() do
      {:ok, event} ->
        broadcast_activity_event(event)
        {:ok, event}
  
      {:error, changeset} ->
        Logger.warning("Dispatch event log failed: #{inspect(changeset)}")
        {:error, changeset}
    end
  end

  @doc """
  All user ids who can see a build's community chat: the owner plus every
  collaborator. Returns a de-duplicated list of integer user ids.
  """
  def audience_user_ids(build_id) do
    # Read-through an open ReadScope: the desk asks for the roster from the
    # brief, the desk itself and the waitlist, each for itself.
    Autogenesis.ReadScope.fetch({:audience_user_ids, build_id}, fn ->
      collaborator_ids =
        Repo.all(
          from c in Collaborator,
            where: c.build_id == ^build_id,
            select: c.user_id
        )

      case cached_build(build_id) do
        %Build{owner_id: owner_id} when not is_nil(owner_id) ->
          Enum.uniq([owner_id | collaborator_ids])

        _ ->
          Enum.uniq(collaborator_ids)
      end
    end)
  end
 
  @doc """
  Read recent dispatch events for a build. Used by the user_activity topic
  resolver. The since_iso filter prevents the notification sweeper from
  re-firing on the same old events; each sweep advances the watermark.
  (An `:exclude_user_id` option no caller passed went – CLEANUP-PLAN §9; the
  user_activity provider excludes the caller in its own query.)
  """
  def list_dispatch_events(build_id, opts \\ []) do
    limit = Keyword.get(opts, :limit, 50)
    since = Keyword.get(opts, :since, nil)

    query = from e in DispatchEvent, where: e.build_id == ^build_id
 
    query =
      case since do
        nil -> query
        %DateTime{} = dt -> from e in query, where: e.inserted_at > ^dt
        iso when is_binary(iso) ->
          case DateTime.from_iso8601(iso) do
            {:ok, dt, _} -> from e in query, where: e.inserted_at > ^dt
            _ -> query
          end
      end
 
    from(e in query, order_by: [desc: e.inserted_at], limit: ^limit)
    |> Repo.all()
  end

end
