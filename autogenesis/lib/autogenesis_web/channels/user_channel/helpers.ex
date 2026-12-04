defmodule AutogenesisWeb.UserChannel.Helpers do
  @moduledoc """
  The private helpers behind the user channel's handlers: build and profile lookups, invites and community, and in-app automations.

  Split out of `AutogenesisWeb.UserChannel` (CLEANUP-PLAN, section 7). Every
  `handle_in/3` and `handle_info/2` clause stays in the channel, in order.
  """

  require Logger
  alias Autogenesis.Builds
  alias Autogenesis.Sandbox
  alias AutogenesisWeb.ChannelSerializers, as: S
  alias Autogenesis.Accounts

  # HOST-PLAN §2: only the columns Build.details_fields/0 names, as strings;
  # the changeset validates shapes (HH:MM, ISO date, ranges). rsvp_closed is
  # not a creation-time declaration.
  # `setting` was missing here while the create page has been sending it since
  # the WHERE section gained its outdoors/indoors chips — so the host declared
  # it, the whitelist dropped it, and intake's guess won every time. It is in
  # Build.details_fields/0 and the details_changeset validates it against the
  # closed vocabulary, so this is a whitelist omission, not a design line.
  # rsvp_closed IS deliberately absent: closing RSVPs is not a creation-time
  # declaration.
  # VIRTUAL-PLAN §1: `channel` and `join_url` join the list the moment the
  # create sheet can send them. There are TWO whitelists on the way in — this
  # one and `Build.details_fields/0` — and create_contract_test exists because
  # `setting` was once on the second and not the first, so the host declared it
  # and the server dropped it silently for weeks. A declaration the host makes
  # and the server discards is invisible from both ends.
  # `time_zone` rides here for VIRTUAL-PLAN §M2: the create sheet declares the
  # host's own zone on an event people join on a link, because "6pm" floating
  # is meaningless across three zones and fails by producing a confidently
  # wrong calendar entry rather than by refusing. In-person events send
  # nothing and stay floating, which is correct and unchanged.
  @details_keys ~w(start_time end_time location cost_per_person cost_currency capacity plus_ones_max rsvp_deadline setting channel join_url time_zone)

  # The picker's own gate. Owner rather than member: `Sandbox.member?/2` is what
  # `rsvp_set` wants, because answering is a thing a guest does; changing how the
  # event LOOKS is not.
  def with_owned_build(socket, build_id, fun) do
    build = Sandbox.get_build(build_id)

    cond do
      is_nil(build) ->
        {:reply, {:error, %{code: "not_found", message: "That event isn't here."}}, socket}

      build.owner_id != socket.assigns.user_id ->
        {:reply, {:error, %{code: "forbidden", message: "Only the owner can change the artwork."}},
         socket}

      true ->
        case fun.(build) do
          {:ok, payload} -> {:reply, {:ok, payload}, socket}
          {:error, payload} -> {:reply, {:error, payload}, socket}
        end
    end
  end

  # Approve = membership NOW (a collaborator row, the same thing accepting an
  # invite creates) — no second acceptance round-trip; asking was the consent.
  # Not allowed back (Autogenesis.EventBans): approving an old request from
  # somebody since banned opens nothing and tells them nothing. The ban
  # settles their waiting requests as declined, so this is the race.
  def approve_join_request(build, requester_id) do
    if Autogenesis.EventBans.banned?(build.id, requester_id),
      do: {:error, :removed},
      else: do_approve_join_request(build, requester_id)
  end

  defp do_approve_join_request(build, requester_id) do
    # Source "approved" — and a row that only came by the link is raised to
    # it, which is how somebody shut out by going invite-only gets back in.
    Autogenesis.Sandbox.add_member(build, requester_id, "approved")

    # Live presence/roster UIs update like any collaborator add.
    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "build_#{build.id}",
      {:collaborator_added, requester_id}
    )

    # Tell the requester they're in (in-app + push; tap-through via build_id).
    Autogenesis.Notifications.deliver(
      %{id: nil, user_id: requester_id, build_id: build.id, channels: ["push"]},
      %{
        rule_id: nil,
        origin: :others,
        user_id: requester_id,
        build_id: build.id,
        topic: "join_approved",
        message: "You're in – you were added to #{build.title}.",
        data: %{"kind" => "join_approved"},
        from_user_ids: [build.owner_id]
      }
    )

    :ok
  end

  def normalize_build_id(id) when is_integer(id), do: id

  def normalize_build_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  def normalize_build_id(_), do: nil

  # The requester as the owner will see them: the name they sign with, else
  # their username — never the email's local part (Sep 2026, see
  # `User.display_handle/1`).
  def requester_display_name(socket) do
    case current_user(socket) do
      %Autogenesis.Accounts.User{} = u -> Autogenesis.Accounts.User.signature_name(u)
      _ -> "Someone"
    end
  end

  # A friend's-event card never carries a street: the venue name only, and only
  # when the event doesn't gate it.
  def scrub_card_location(details, build) do
    case {Map.get(build, :guest_privacy) || "open", details["location"]} do
      {"open", %{} = loc} -> Map.put(details, "location", %{"name" => loc["name"]})
      {_, _} -> Map.put(details, "location", nil)
    end
  end

  # Non-raising lookup for the ACTING user. The socket token outlives the account
  # row (stateless Phoenix.Token), so any handler that assumed the row still
  # exists could crash the channel with Ecto.NoResultsError. Self-referential
  # handlers below fetch through this and degrade via `account_gone_reply/1`.
  def current_user(socket), do: Accounts.get_user(socket.assigns.user_id)

  # The acting account is gone: tell the client (which clears its token and
  # returns to sign-in) and stop THIS channel cleanly instead of raising.
  def account_gone_reply(socket) do
    {:stop, :normal,
     {:error,
      %{
        "code" => "account_deleted",
        "message" => "This account no longer exists. Please sign in again."
      }}, socket}
  end

  def do_update_profile(user, params, socket) do
    case Accounts.update_profile(user, params) do
      {:ok, updated} ->
        # Dark mode is the ACCOUNT's (HOUSE-PALETTE-PLAN): its other open
        # devices follow now, not at their next sign-in.
        if updated.dark_mode != user.dark_mode do
          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "user_builds_#{updated.id}",
            {:house_look, updated.dark_mode}
          )
        end

        {:reply, {:ok, %{"profile" => serialize_profile(updated)}}, socket}

      {:error, cs} ->
        {:reply,
         {:error,
          %{
            "code" => "invalid",
            "message" => format_changeset_errors(cs),
            "field_errors" => changeset_field_errors(cs)
          }}, socket}
    end
  end

  # Turn a rejected password changeset into a human message ("Password should be
  # at least 8 character(s)."), interpolating Ecto's %{count}-style placeholders.
  def password_error(%Ecto.Changeset{} = changeset) do
    case changeset.errors[:password] do
      {msg, opts} ->
        rendered =
          Enum.reduce(opts, msg, fn {k, v}, acc ->
            String.replace(acc, "%{#{k}}", to_string(v))
          end)

        "Password " <> rendered <> "."

      _ ->
        "Password is invalid."
    end
  end

  def do_delete_account(user, socket) do
    case Accounts.delete_user_account(user) do
      {:ok, _deleted} ->
        # Tear down EVERY live socket for this account (this tab and any others).
        # `id/1` on UserSocket returns "user_socket:<id>"; broadcasting the
        # reserved "disconnect" event on that topic makes Phoenix close those
        # transports. Without this the current session stays alive on a now-
        # deleted account until the tab is closed. The reply below is flushed
        # before the disconnect lands, so the client still learns it succeeded.
        AutogenesisWeb.Endpoint.broadcast(
          "user_socket:#{socket.assigns.user_id}",
          "disconnect",
          %{}
        )

        {:reply, {:ok, %{"deleted" => true}}, socket}

      {:error, reason} ->
        {:reply,
         {:error,
          %{
            "code" => "delete_failed",
            "message" => "Could not delete the account. Please try again.",
            "detail" => inspect(reason)
          }}, socket}
    end
  end

  def do_check_username(user, username, socket) do
    available =
      cond do
        # Empty or whitespace: not a real query.
        String.trim(username) == "" -> false
        # The user's own current username — show "available" so the Save
        # button enables even when they haven't changed anything.
        user.username && String.downcase(user.username) == String.downcase(username) -> true
        # Anyone else has it, or ever had it (ADDRESS-PLAN: an old handle is
        # still in the links its holder sent)?
        true -> Accounts.username_available?(username, user.id)
      end

    {:reply, {:ok, %{"available" => available, "username" => username}}, socket}
  end

  def do_set_username(user, username, socket) do
    case Accounts.set_username(user, username) do
      {:ok, updated} ->
        {:reply, {:ok, %{"profile" => serialize_profile(updated)}}, socket}

      {:error, cs} ->
        {:reply,
         {:error,
          %{
            "code" => "invalid",
            "message" => format_changeset_errors(cs),
            "field_errors" => changeset_field_errors(cs)
          }}, socket}
    end
  end

  def toggle_memory_like(socket, id, ref, verb) do
    user_id = socket.assigns.user_id

    with true <- Autogenesis.SpamGuard.allow?({:memory_like, user_id}, [{60, 60}, {400, 3600}]),
         build_id when is_integer(build_id) <- normalize_int(id, nil),
         %{} = build <- memorable(user_id, build_id) do
      key = to_string(user_id)

      case verb do
        :like -> Autogenesis.MemoryLikes.like(build.id, ref, key)
        :unlike -> Autogenesis.MemoryLikes.unlike(build.id, ref, key)
      end

      Autogenesis.Funnel.track("media_liked", %{
        user_id: user_id,
        build_id: build.id,
        props: %{"surface" => "memory_or_album", "liked" => verb == :like}
      })

      {:reply,
       {:ok,
        %{
          "media" => ref,
          "likes" => Map.get(Autogenesis.MemoryLikes.counts(build.id), ref, 0),
          "liked" => verb == :like
        }}, socket}
    else
      false ->
        {:reply, {:error, %{code: "rate_limited", message: "Slow down a moment."}}, socket}

      _ ->
        {:reply, {:error, %{code: "not_found", message: "That one isn't yours to open."}}, socket}
    end
  end

  # Everything this person is on plus everything they were released from,
  # counted once each. Same pair as `memorable/2`, which is what makes the
  # album and the door it opens agree about what is theirs.
  def album_builds(user_id) do
    # Not the events this person hid from their own memories (Sep 25 2026).
    hidden = Autogenesis.PublicMemories.hidden_ids(user_id)

    (Builds.list_for_user(user_id) ++ Autogenesis.Memberships.memory_builds(user_id))
    |> Enum.uniq_by(& &1.id)
    |> Enum.reject(&MapSet.member?(hidden, &1.id))
  rescue
    _ -> []
  end

  # The build behind a memory: one this viewer still has, or one they were
  # released from. Never a parameter-supplied identity — see above.
  def memorable(user_id, build_id) do
    case Builds.list_for_user(user_id) |> Enum.find(&(&1.id == build_id)) do
      %{} = build ->
        build

      _ ->
        user_id
        |> Autogenesis.Memberships.memory_builds()
        |> Enum.find(&(&1.id == build_id))
    end
  end

  # =====================================================================
  # HELPERS
  # =====================================================================

  def build_user_context(socket) do
    base =
      case socket.assigns[:device_location] do
        %{lat: lat, lon: lon} -> %{lat: lat, lon: lon}
        _ -> %{}
      end

    case socket.assigns[:device_locale] do
      l when is_binary(l) and l != "" -> Map.put(base, "locale", l)
      _ -> base
    end
  end

  # BCP-47 only, and short: this is a tag off an untrusted client that ends up
  # deriving a currency.
  def device_tag(%{"locale" => l}) when is_binary(l) and l != "",
    do: String.slice(l, 0, 20)

  def device_tag(_), do: nil

  # IANA-ish only ("Region/City"), the same guard the build channel applies:
  # a bare abbreviation ("EST") names no country and must not be treated as
  # if it did.
  def device_zone(%{"timezone" => tz}) when is_binary(tz) and tz != "" do
    if String.contains?(tz, "/"), do: String.slice(tz, 0, 64), else: nil
  end

  def device_zone(_), do: nil

  # ---- helper: lenient int parsing for paginate params ----

  def normalize_int(v, _default) when is_integer(v), do: v

  def normalize_int(v, default) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n
      _ -> default
    end
  end

  def normalize_int(_, default), do: default

  # Card shape for the Friends' Apps feed. Includes the owner's public_user
  # so the UI can show attribution.
  def friend_app_card(build) do
    owner = Accounts.get_user!(build.owner_id)

    AutogenesisWeb.ChannelSerializers.build_summary(build, "viewer")
    |> Map.put("owner", AutogenesisWeb.ChannelSerializers.public_user(owner))
  end

  def do_set_visibility(build_id, visibility, socket, domain \\ nil) do
    user_id = socket.assigns.user_id
    legacy_public = visibility == "public"
    # Legacy client compatibility: old pickers still send "sharable"/"unlisted"
    # and, since ADDRESS-PLAN, "public"; map them onto the ladder.
    visibility = Autogenesis.Visibility.migrate_value(visibility)
    from = case Sandbox.get_build(build_id) do
      %{visibility: v} -> v
      _ -> nil
    end

    case Sandbox.set_visibility(build_id, visibility, user_id, domain: domain) do
      {:ok, updated_build} ->
        Autogenesis.BuildEvents.record(build_id, user_id, "visibility_changed", %{to: visibility})

        # TEAMS-PLAN §1: the domain door opened (or pointed somewhere new).
        if visibility == "domain" do
          Autogenesis.Funnel.track("door_domain_set", %{
            user_id: user_id,
            build_id: build_id,
            props: %{"from" => from, "edu" => String.ends_with?(to_string(updated_build.door_domain), ".edu")}
          })
        end

        if from != visibility do
          Autogenesis.Funnel.track("access_changed", %{
            user_id: user_id,
            build_id: build_id,
            props: %{"from" => from, "to" => visibility, "legacy_public" => legacy_public}
          })
        end

        # "Published" in funnel terms = the event became reachable beyond the
        # allowlist (the link rung).
        if visibility == "link" do
          Autogenesis.Funnel.track("build_published", %{
            user_id: user_id,
            build_id: build_id,
            props: %{visibility: visibility}
          })
        end

        Phoenix.PubSub.broadcast(
          Autogenesis.PubSub,
          "build_#{build_id}",
          {:visibility_changed, updated_build}
        )

        builds = Builds.list_for_user(user_id)

        # THE SWITCH IS A DECISION (Sep 17 2026): going invite-only stops
        # opening the door for people who only came by the link, so the reply
        # says how many there are and the app asks "keep them?" (build channel
        # `link_participants` / `resolve_link_participants`). 0 on the link rung.
        # TEAMS-PLAN §1: going to the domain door asks the same about the
        # people who came by the link and are not at the domain.
        link_count =
          if visibility in ["private", "domain"] and from != visibility,
            do: length(Sandbox.link_participants(build_id)),
            else: 0

        {:reply,
         {:ok,
          %{
            "build" => S.build_summary(updated_build, role_for(updated_build, user_id)),
            "builds" => S.build_summaries(builds, &role_for(&1, user_id), viewer: user_id),
            "link_participants" => link_count
          }}, socket}

      {:error, "only the owner can change visibility"} ->
        {:reply,
         {:error, %{"code" => "forbidden", "message" => "Only the owner can change visibility"}},
         socket}

      {:error, {:changeset, cs}} ->
        msg = cs.errors |> Enum.map(fn {f, {m, _}} -> "#{f}: #{m}" end) |> Enum.join("; ")
        {:reply, {:error, %{"code" => "invalid", "message" => msg}}, socket}

      {:error, reason} when is_binary(reason) ->
        {:reply, {:error, %{"code" => "error", "message" => reason}}, socket}

      {:error, _other} ->
        {:reply, {:error, %{"code" => "unknown", "message" => "Could not change visibility"}},
         socket}
    end
  end

  def require_username(socket) do
    user = Accounts.get_user!(socket.assigns.user_id)

    if Accounts.has_username?(user) do
      {:ok, user}
    else
      {:error,
       {:error,
        %{
          "code" => "needs_username",
          "message" => "Set a username to continue."
        }}}
    end
  end

  # Somebody on the event who can still open it: the owner, a member, or a
  # link participant while the link is open (Sandbox.admitted_member?/2).
  def fetch_authorized(build_id, user_id) do
    try do
      build = Sandbox.get_build!(build_id)

      if build.owner_id == user_id or Sandbox.admitted_member?(build, user_id) do
        {:ok, build}
      else
        {:error, "Not permitted"}
      end
    rescue
      Ecto.NoResultsError -> {:error, "Build not found"}
    end
  end

  # THE EVENT'S NAME AND FACE ARE THE HOSTS' (Sep 17 2026). The title feeds
  # the address, the share card, every message and push; it used to be
  # renameable by anyone on the list, which a single RSVP put you on.
  # Owner or co-host. A refusal is counted (`privileged_refused`).
  def fetch_hosted(build_id, user_id, call) do
    try do
      build = Sandbox.get_build!(build_id)

      if Sandbox.host?(build, user_id) do
        {:ok, build}
      else
        Autogenesis.Funnel.track("privileged_refused", %{
          user_id: user_id,
          build_id: build.id,
          props: %{"call" => call, "reason" => "not_host"}
        })

        {:error, "Only a host can change that."}
      end
    rescue
      Ecto.NoResultsError -> {:error, "Build not found"}
    end
  end

  def fetch_owned(build_id, user_id) do
    try do
      build = Sandbox.get_build!(build_id)

      if build.owner_id == user_id do
        {:ok, build}
      else
        {:error, "Only the owner can do that"}
      end
    rescue
      Ecto.NoResultsError -> {:error, "Build not found"}
    end
  end

  def role_for(build, user_id) do
    if build.owner_id == user_id, do: "owner", else: "collaborator"
  end

  # UX-AUDIT-5 H2: must a one-tap Going from outside the event (the home
  # screen's menu, an invitation) go through the event's Going step instead?
  # See `Rsvps.going_step?/3`.
  def step_first?(build, member_key) do
    ast = AutogenesisWeb.BuildChannel.Support.decode_ast(build)
    Autogenesis.Rsvps.going_step?(build, ast, Autogenesis.Rsvps.get(build.id, member_key))
  end

  # The caller's coarse location from a create payload (2dp), or %{}.
  def extract_user_context(%{"user_context" => %{"lat" => lat, "lon" => lon}})
       when is_number(lat) and is_number(lon),
       do: %{lat: Float.round(lat * 1.0, 2), lon: Float.round(lon * 1.0, 2)}

  def extract_user_context(_), do: %{}

  # ---- creation-contract param whitelists (events pivot) -------------------
  # Unknown/garbage values degrade to nil ("didn't say") rather than erroring:
  # the create sheet is optional by design, and an older client sending
  # nothing must keep working forever.
  # THE DECLARED FACTS, ONE LIST, TWO DOORS.
  #
  # The create sheet and the gallery's details step ask the same questions and
  # send the same keys, so they read through the SAME whitelist — the create
  # lane adds its two generation-time constraints on top. A second door with
  # its own list is a second place for a key to be silently dropped, which is
  # how `setting` went missing for weeks: declared by the host, discarded here,
  # visible from neither end (see create_contract_test).
  # The name the host typed on the clone's details step. NOT part of
  # `declared_facts/1`: the prompt lane has no such field, because there the
  # title comes back from generation. nil (or blank) keeps the template's own
  # title, which is what every clone had before.
  def clone_title(t) when is_binary(t) do
    case t |> String.trim() |> String.slice(0, 120) do
      "" -> nil
      name -> name
    end
  end

  def clone_title(_), do: nil

  def declared_place_vote(v) when is_boolean(v), do: v
  def declared_place_vote(_), do: nil

  # The confirm's pre-write check (see set_build_facts): the event as these
  # facts would leave it, handed to the one reader of what it owes.
  def retract_blocked(_build, _facts, %{"confirm_retract" => true}), do: nil

  def retract_blocked(build, facts, _params) do
    {lifecycle, param} =
      case facts[:declared_lifecycle] do
        nil ->
          {build.lifecycle, build.lifecycle_param}

        l ->
          Autogenesis.Sandbox.Build.settle_declaration(l, facts[:declared_lifecycle_param])
      end

    location =
      case facts[:declared_details] do
        %{"location" => loc} -> loc
        _ -> build.location
      end

    next = %{lifecycle: lifecycle, lifecycle_param: param, location: location}

    next =
      case facts[:declared_place_vote] do
        v when is_boolean(v) -> Map.put(next, :place_vote, v)
        _ -> next
      end

    Autogenesis.GroupPicks.votes_at_stake(build, next)
  end

  def declared_lifecycle(%{"lifecycle" => l}) do
    if l in Autogenesis.Sandbox.Build.valid_lifecycles(), do: l, else: nil
  end

  def declared_lifecycle(_), do: nil

  def declared_lifecycle_param(%{"lifecycle" => l, "param" => p})
       when is_binary(p) and p != "" do
    case l do
      # A declared cadence must survive the grammar — a malformed one is
      # dropped here so it can never poison the rail/sweeper projections.
      "recurring" -> if Autogenesis.Cadence.valid?(p), do: p, else: nil
      "dated" -> String.slice(p, 0, 80)
      # DECIDE TOGETHER: a tbd param is not a date or a cadence, it is the
      # SHAPE the group is deciding toward, and it decides which instrument
      # the page is required to carry. Dropping it here (the `_` clause used
      # to) is exactly how the `setting` chip was silently lost once before.
      "tbd" -> if p in Autogenesis.Sandbox.Build.tbd_targets(), do: p, else: nil
      _ -> nil
    end
  end

  def declared_lifecycle_param(_), do: nil

  # ROUND-DAY-PLAN: "guests" (a vote) or "host" (announced), only where the
  # declared shape leaves the day open – an undecided date, or a repeat whose
  # day changes. Anything else is dropped: a fixed day has nobody picking it.
  def declared_day_by(%{"lifecycle" => l, "day_by" => v} = shape) when v in ["guests", "host"] do
    open? =
      l == "tbd" or
        (l == "recurring" and Autogenesis.Cadence.floating?(shape["param"])) or
        (l == "recurring" and shape["param"] in [nil, ""])

    if open?, do: v, else: nil
  end

  def declared_day_by(_), do: nil

  def declared_audience(a) when a in ~w(invite_only link domain), do: a
  # TEAMS-PLAN §1: the create sheet names the domain in the same answer.
  def declared_audience("domain:" <> _domain), do: "domain"
  # An old client's third answer; the rung folded into link (ADDRESS-PLAN).
  def declared_audience("public"), do: "link"
  def declared_audience(_), do: nil

  @doc "TEAMS-PLAN §1: the domain a `domain:<domain>` audience names, else nil."
  def declared_audience_domain("domain:" <> d) when d != "", do: d
  def declared_audience_domain(_), do: nil

  # A series: ISO date only, never in the past — a last day already gone
  # would end the series the moment it was created.
  def declared_series_end(%{"lifecycle" => "recurring", "ends_on" => e}) when is_binary(e) do
    case Date.from_iso8601(String.slice(e, 0, 10)) do
      {:ok, d} -> if Date.compare(d, Date.utc_today()) == :lt, do: nil, else: Date.to_iso8601(d)
      _ -> nil
    end
  end

  # MULTIDAY-PLAN: "Several days" declares a dated event's LAST day on the same
  # key a series uses — one time shape, one second date. Only the SHAPE is
  # checked here (an ISO day); whether it lands after the first day and within
  # `Build.max_span_days/0` is judged where the first day is known for certain
  # (`Builds.apply_creation_declarations/3` can keep the row's own date), and
  # the changeset holds the line after that. A PAST end is allowed: a past
  # event recorded through the create door ran on days that have gone.
  def declared_series_end(%{"lifecycle" => "dated", "ends_on" => e}) when is_binary(e) do
    case Date.from_iso8601(String.slice(e, 0, 10)) do
      {:ok, d} -> Date.to_iso8601(d)
      _ -> nil
    end
  end

  def declared_series_end(_), do: nil

  @doc """
  MULTIDAY-PLAN §8: how many days the create declaration says the event runs,
  for the create funnel event's `days` prop. 1 for everything but a dated
  declaration whose last day lands after its first (and within the platform's
  span limit) — the same span the build row will hold.
  """
  def declared_days(%{"lifecycle" => "dated", "param" => p} = shape) when is_binary(p) do
    with {:ok, first} <- Date.from_iso8601(String.slice(p, 0, 10)),
         e when is_binary(e) <- declared_series_end(shape),
         {:ok, last} <- Date.from_iso8601(e),
         n when n > 1 <- Date.diff(last, first) + 1,
         true <- n <= Autogenesis.Sandbox.Build.max_span_days() do
      n
    else
      _ -> 1
    end
  end

  def declared_days(_), do: 1

  # PAST-PLAN §4: the create sheet's "Add past event" door. It rides the TIME
  # SHAPE rather than `details` because it is a fact about WHEN — the same
  # place `ends_on` sits — and because `details` has its own narrower
  # creation-time whitelist (@details_keys) that this is deliberately not in.
  #
  # ONLY THE SHAPE IS CHECKED HERE. Whether the date it claims has actually
  # passed is `Build.details_changeset`'s rule, and it belongs there because
  # set_event_details is a second door into the same column — a second copy of
  # the predicate is how two doors come to disagree.
  def declared_retro(%{"lifecycle" => "dated", "past" => true}), do: true
  def declared_retro(_), do: false

  # CREATE-PLAN §0 — the device's own ISO date, kept to the shape Intake will
  # accept. The real bound (within a day of UTC) lives THERE, next to the value
  # it protects and reachable by every caller; this is only the socket
  # boundary refusing a shape.
  def creator_today(d) when is_binary(d) do
    case Date.from_iso8601(String.trim(d)) do
      {:ok, _} -> String.trim(d)
      _ -> nil
    end
  end

  def creator_today(_), do: nil

  def declared_details(%{} = details) do
    details
    |> Map.take(@details_keys)
    |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
    |> Map.new()
    |> case do
      m when map_size(m) == 0 -> nil
      m -> m
    end
  end

  def declared_details(_), do: nil

  def cohost_emails(list) when is_list(list) do
    list
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
    |> Enum.filter(&String.contains?(&1, "@"))
    |> Enum.uniq()
    |> Enum.take(5)
  end

  def cohost_emails(_), do: []

  # Best-effort analytics: one row per notification/automation creation attempt,
  # capturing prompt → resolved kind → outcome → error reason → Gemini cost.
  def log_notification_request(surface, build_id, user_id, prompt, result) do
    {outcome, kind, reason} =
      case result do
        {:ok, %{"status" => status} = r} ->
          {to_string(status), r["kind"], nil}

        {:ok, r} when is_map(r) ->
          {"created", r["kind"], nil}

        {:error, reason} when is_binary(reason) ->
          {"error", nil, reason}

        _ ->
          {"error", nil, "unknown"}
      end

    Autogenesis.NotificationRequest.record(%{
      surface: surface,
      build_id: build_id,
      user_id: user_id,
      prompt: prompt,
      kind: kind,
      outcome: outcome,
      error_reason: reason
    })
  end

  def sanitize_quiet_hours(qh) do
    enabled = qh["enabled"] == true
    start_s = to_string(qh["start"] || "22:00")
    end_s = to_string(qh["end"] || "07:00")

    offset =
      case qh["utc_offset_minutes"] do
        n when is_integer(n) and n >= -840 and n <= 840 -> n
        _ -> 0
      end

    if Regex.match?(~r/^([01]\d|2[0-3]):[0-5]\d$/, start_s) and
         Regex.match?(~r/^([01]\d|2[0-3]):[0-5]\d$/, end_s) do
      {:ok,
       %{
         "enabled" => enabled,
         "start" => start_s,
         "end" => end_s,
         "utc_offset_minutes" => offset
       }}
    else
      :error
    end
  end

  def build_ast_ok?(build_id) do
    build = Autogenesis.Sandbox.get_build!(build_id)
    is_binary(build.raw_code) and build.raw_code not in ["", "bad_code"]
  rescue
    _ -> false
  end

  # Serializes the {atom, ...} tuples Social returns into JSON-friendly maps.

  def serialize_relationship({:none}), do: %{"status" => "none"}

  def serialize_relationship({:pending, friend_id, direction}) do
    %{
      "status" => "pending",
      "friend_id" => friend_id,
      "direction" => Atom.to_string(direction)
    }
  end

  def serialize_relationship({:accepted, friend_id}) do
    %{"status" => "accepted", "friend_id" => friend_id}
  end

  def serialize_relationship({:blocked, _}) do
    # If a search result somehow leaked a blocked relationship, present it
    # as "none" — we don't want the UI to expose blocked status of others.
    %{"status" => "none"}
  end

  def serialize_rule(rule, build_ok?) do
    %{
      "id" => rule.id,
      "build_id" => rule.build_id,
      "topic" => rule.topic,
      "params" => rule.params,
      "trigger_clauses" => rule.trigger_clauses,
      "trigger_combinator" => rule.trigger_combinator,
      "target_state_key" => rule.target_state_key,
      "poll_interval_minutes" => rule.poll_interval_minutes,
      "display_text" => rule.display_text,
      "message_template" => rule.message_template,
      "enabled" => rule.enabled,
      "channels" => rule.channels || ["in_app"],
      # What the client may offer edit controls for. NOT every rule is fully
      # editable: $changed rules have no threshold clauses, and rules on
      # broken/missing builds can't be semantically re-translated.
      "editable" => Autogenesis.Notifications.editability(rule, build_ok?),
      # EVENT-ALERTS-PLAN §3.4: an event alert is changed by RE-PREVIEWING it
      # on the build channel (`preview_watch` with rule_id), so the host reads
      # the new sentence before saving — older event alerts too, unless that
      # would drop a page effect (`Watch.previewable?/1`). Everything else
      # keeps `edit_notification_rule_prompt`.
      "event_shape" => Autogenesis.Watch.previewable?(rule),
      # Which of the four it is (count · time · still · named), so "Change
      # it" suggests a change that fits (WALK-LOG journey 4: a time alert was
      # offered "Only once 25 are going"). nil for an alert older than shapes.
      "shape_kind" => get_in(rule.shape || %{}, ["kind"]),
      "last_checked_at" => rule.last_checked_at,
      # Effects: what this rule DOES beyond notifying — so the Watching list
      # can show "→ set mood to sad" and offer Run now.
      "has_effects" => (rule.on_fire_actions || []) != [],
      "effect_summary" => rule_effect_summary(rule),
      "last_fired_at" => rule.last_fired_at,
      "fire_count" => rule.fire_count || 0,
      # System-paused (build evolved away the target): the client shows a
      # warning chip + one-tap Fix that re-translates source_prompt.
      "paused_reason" => rule.paused_reason,
      "source_prompt" => rule.source_prompt,
      # Baseline anchor for "from now" rules (display only).
      "baseline" => rule.baseline,
      "inserted_at" => rule.inserted_at
    }
  end

  defp rule_effect_summary(rule) do
    case rule.on_fire_actions do
      [action | _] when is_map(action) ->
        case Autogenesis.Automations.describe_action(action) do
          desc when is_binary(desc) and desc != "" -> desc
          _ -> action["type"]
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  def serialize_profile(user) do
    %{
      "id" => user.id,
      "email" => user.email,
      # Email verification state (magic-link confirmation). Drives the
      # verify-your-email card in settings.
      "email_verified" => not is_nil(user.confirmed_at),
      "username" => user.username,
      "profile_icon_url" => user.profile_icon_url,
      "signature_name" => Autogenesis.Accounts.User.signature_name(user),
      "signature_font" => user.signature_font,
      "hide_email_from_others" => user.hide_email_from_others,
      # DARK MODE (HOUSE-PALETTE-PLAN) – the account's look for Mimi's own
      # screens; the app applies it wherever this account signs in.
      "dark_mode" => user.dark_mode,
      # WHO MAY SEE MY EMAIL - "everyone" | "friends" | "nobody".
      "contact_visibility" => user.contact_visibility,
      # Platform-wide content language — the `language` primitive a page reads
      # for its owner and caller. The settings UI round-trips this via update_profile.
      "content_language" => user.content_language || "en",
      # CAPABILITY LAYER (Phase 2): locale (formatting) + published timezone.
      # null = auto (session-derived); the settings UI round-trips both.
      "locale" => user.locale,
      "timezone" => user.timezone,
      "notification_prefs" => user.notification_prefs || %{},
      # Socials registry (Phase 3 profile primitives) — the settings UI
      # round-trips this map; builds read it only through the primitives.
      "socials" => Autogenesis.Accounts.User.socials(user),
      # Identity registry (Phase 3 capability layer) — pronouns; same round-trip.
      "identity" => Autogenesis.Accounts.User.identity(user),
      # Payments registry (Phase 5) — the user's own payment destinations, shown
      # in settings. A MEMBER's is never serialized to another viewer (mediated).
      "payments" => Autogenesis.Accounts.User.payments(user),
      # Needs (CARE-PLAN §1) — dietary + access; prefills the RSVP step,
      # "Remember for next time" writes back; hosts of events you answer
      # see it, nobody else. Settings round-trips it via update_profile.
      "needs" => Autogenesis.Accounts.User.needs(user),
      # BRAND (owner, Sep 22 2026) – logo, dark-background logo, colours and
      # the new-events switch. Settings round-trips the whole map via
      # update_profile; `Brand.normalize/1` decides what is kept.
      "brand" => Autogenesis.Brand.get(user),
      # TEAMS-PLAN §1 – the domains this person may open an event to ("Anyone
      # at lincoln.edu"): their proven addresses that are not free mail.
      "door_domains" => Autogenesis.DomainDoor.domains_for(user),
      # TEAMS-PLAN §2 – the teams this person is on or invited to: Profile
      # settings' rows, the create sheet's "Host as", Event settings' "Hosted by".
      "teams" => Autogenesis.Teams.summaries(user),
      "needs_vocabulary" => Autogenesis.Needs.vocabulary(),
      "seen_first_build_hint" => user.seen_first_build_hint,
      "seen_home_tour" => user.seen_home_tour,
      # SHELL-PLAN §4 — the viewer's half of the memories badge. The event's
      # half rides each row (`memories_at`); the client subtracts one from the
      # other, which is the only place a per-person comparison can be made
      # without asking the server per event on every open. nil = never opened
      # the grid, and a person with no history gets no badge.
      "memories_seen_at" =>
        user.memories_seen_at && DateTime.to_iso8601(user.memories_seen_at),
      # signature_name above is the DERIVED display value (falls back to the
      # handle), so the client can't tell "set" from "fallback" — this boolean
      # says whether the user actually SET a name, so onboarding knows when to
      # ask for one.
      "has_display_name" => is_binary(user.signature_name) and user.signature_name != ""
    }
  end

  def format_changeset_errors(cs) do
    cs.errors
    |> Enum.map(fn {field, {msg, _opts}} -> "#{field} #{msg}" end)
    |> Enum.join("; ")
  end

  defp changeset_field_errors(cs) do
    cs.errors
    |> Enum.into(%{}, fn {field, {msg, _opts}} -> {to_string(field), msg} end)
  end

  def serialize_delivery(%Autogenesis.Notifications.Delivery{} = d, titles) do
    %{
      "id" => d.id,
      "rule_id" => d.rule_id,
      "build_id" => d.build_id,
      # The event this is about, by name. nil for an alert with no event
      # behind it, which the row reads as "no chip" rather than as a fallback
      # label — a generic word in the slot where a name belongs is worse than
      # an empty slot.
      "build_title" => Map.get(titles, d.build_id),
      "topic" => d.topic,
      "message" => d.message,
      "data" => d.data,
      "inserted_at" => d.inserted_at && DateTime.to_iso8601(d.inserted_at),
      "read_at" => d.read_at && DateTime.to_iso8601(d.read_at)
    }
  end
end
