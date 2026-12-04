defmodule Autogenesis.Accounts.MemberProfile do
  @moduledoc """
  The SINGLE authorization codepath for resolving ANOTHER person's facets.

  Reused by the `$member.<ref>.*` resolver (`action_executor.ex` + client display)
  and every mediated capability action (Phase 5). Runs
  `CapabilityPolicy.can_view?/3` per facet, NEVER returns a `:mediated` raw value,
  and denies to the EMPTY CONVENTION (`""`) instead of raising — an external/guest
  viewer simply resolves nothing, no error, no leak.

  ## Identity space

  `member_id` shares the same identity space as `caller_id`:

    * an integer account id → the real user profile
    * a binary guest/participant token → the guest profile (display name via
      `Participants`, every other facet empty)

  ## Values (Phase 4)

  `facet_value/2` reads real facets off the loaded subject: identity
  (name/avatar/pronouns), the locale/time group (via `Locale.display_facets`,
  stored-only — a member's timezone is their PUBLISHED zone), language, and
  socials. Payments/contact are never values here — they are `:mediated`, so
  `can_view?` denies and they are only reachable through a Phase-5 action.
  """

  import Ecto.Query
  alias Autogenesis.Repo
  alias Autogenesis.CapabilityPolicy
  alias Autogenesis.Accounts.User
  alias Autogenesis.Locale

  @locale_facets ~w(locale timezone currency measurement_system date_format time_format first_day_of_week)

  # ==========================================================================
  # WHAT A $member READ CAN ACTUALLY RETURN — the list `facet_value/2` has a
  # branch for. Two different things decide whether a facet resolves, and both
  # have to say yes: CapabilityPolicy decides whether the VIEWER may see it,
  # and this decides whether there is a value to see at all.
  #
  # They do not agree, and the disagreement is invisible from either side:
  # every `permissions` facet is scoped :members (so can_view? permits it) and
  # facet_value has no branch for one, so `$member.<ref>.is_owner` authorizes
  # fine and returns "". Listing them as readable would be a lie in the other
  # direction from the one the doctrine used to tell.
  #
  # Kept beside facet_value/2 on purpose — a new branch there wants a name
  # here in the same commit, and member_facets_test fails if the two drift
  # (it asserts every listed facet resolves for a real subject and every
  # unlisted one does not).
  @value_facets ~w(name avatar pronouns language)

  @doc "Facets `facet_value/2` can produce a value for, before authorization."
  def value_facets, do: @value_facets ++ @locale_facets ++ User.social_fields()

  @doc """
  The facets a `$member.<ref>.<facet>` read RESOLVES for an ordinary member —
  a value exists AND the viewer is allowed it. Everything else in the registry
  is either mediated (payments, contact, needs — reachable only as an action),
  renderer-only, or has no value behind it.

  This is the list the doctrine renders. It used to be five names typed by
  hand (name, avatar, pronouns, timezone, locale) against a registry holding
  twenty-two, so the builder was told a dozen real facets did not exist.

  `:circle` BELONGS HERE FOR THE SAME REASON `:members` DOES — it is a
  SUPERSET of it (both members of this build, or a friend, or somebody the
  viewer has been at an event with), so a reference on a page resolves exactly
  where it resolved before. Leaving it out would have taken the name, the
  avatar, the pronouns and all four handles OUT of the doctrine the day their
  scope widened, which is the same "told a dozen real facets did not exist"
  failure this list was written to end, arriving from the other direction.
  """
  def readable_facets do
    Enum.filter(value_facets(), fn f ->
      CapabilityPolicy.scope_for(CapabilityPolicy.group_for(f), f) in
        [:members, :circle, :public]
    end)
  end

  @doc """
  The facet reference rendered for the prompt: one line per group, the facets
  in it, and whether a $member read returns anything.
  """
  def facet_block do
    readable = readable_facets()

    CapabilityPolicy.groups()
    |> Enum.map(fn group ->
      facets = CapabilityPolicy.facets_in_group(group) |> Enum.sort()
      {group, facets, Enum.filter(facets, &(&1 in readable))}
    end)
    |> Enum.reject(fn {_g, facets, _r} -> facets == [] end)
    |> Enum.map_join("\n", fn {group, facets, ok} ->
      {verdict, note} =
        cond do
          ok == facets -> {"yes", ""}
          ok == [] -> {"NO ", " — " <> mediation_note(group)}
          true -> {"part", " — not " <> Enum.join(facets -- ok, ", ")}
        end

      "      " <>
        String.pad_trailing(to_string(group), 14) <>
        String.pad_trailing(verdict, 6) <> Enum.join(facets, ", ") <> note
    end)
  end

  defp mediation_note(:payments),
    do: "use pay_member / request_from_member / show_payment_methods"

  defp mediation_note(:contact), do: "use notify_contact / contact_member"
  defp mediation_note(:needs), do: "the RSVP's own `needs` prop, and counts only"

  defp mediation_note(:permissions),
    do: "the VIEWER's own are on $context ($context.is_owner); there is no reading another member's"

  defp mediation_note(_), do: "renderer-owned, never a synced value"

  @doc """
  Project the visible value of `group_or_facet` for `member_id`, as seen by
  `viewer` (see `CapabilityPolicy.can_view?/3` for the `viewer` shape).

    * a single facet (`"timezone"`) → the scalar value, or `""` when denied
    * a group (`:identity`) → a map `%{facet => value}` of the group's facets

  Never raises; never returns a mediated raw value.
  """
  def project(viewer, member_id, group_or_facet) do
    member_id = normalize_member_id(member_id)
    subject = load_subject(viewer, member_id)
    project_from(viewer, member_id, subject, group_or_facet)
  end

  @doc """
  Batch variant: project one facet OR group across many `member_ids`, returning
  `%{member_id => projected}`. Account subjects are loaded in ONE query; the
  authorization checks (cheap `exists?`/graph lookups) stay per-member. The
  batch-authorized entry point for list bindings (a List reading
  `$member.$item.created_by.avatar` resolves its rows through here).
  """
  def project_many(viewer, member_ids, group_or_facet) when is_list(member_ids) do
    # Keyed by the CALLER'S original id (a directory built from stringified ids
    # must be able to look its own keys back up); normalization applies only to
    # subject loading + authorization.
    ids = Enum.uniq(member_ids)
    normalized = Map.new(ids, fn id -> {id, normalize_member_id(id)} end)
    users = preload_users(Map.values(normalized))

    for member_id <- ids, into: %{} do
      norm = Map.fetch!(normalized, member_id)
      subject = subject_for(viewer, norm, users)
      {member_id, project_from(viewer, norm, subject, group_or_facet)}
    end
  end

  # ====================================================================
  # MEDIATED CAPABILITY TARGETS (Phase 5)
  # ====================================================================
  # The ONLY path that reads payment/contact values. NEVER exposed as a
  # readable facet, NEVER in synced state — delivered only through a capability
  # action's resolution.
  #
  # CONSENT IS NO LONGER "BOTH ON THE LIST" (Sep 17 2026). One RSVP put an
  # account on the list, and the target id is the caller's to name, so that
  # rule handed any stranger with the link every member's Venmo, email and
  # phone. Now:
  #
  #   * PAYMENT — the payee must be in a settle-up transfer with the caller,
  #     either way round (`Autogenesis.SettleUp.relation/3`), whenever the page
  #     has a settle-up the server can read. Only where it has none does the
  #     standing rule below decide.
  #   * CONTACT, and payment without a settle-up — BOTH are members (invited,
  #     approved, a redeemed code or a host: never somebody who only came by
  #     the link), and the event's guest list lets the caller see the other
  #     person (`GuestPrivacy.list_allowed?/2`, or they are a host).
  #
  # The verdicts are public so the channel can count a refusal by its reason.

  @doc "`:ok` or `{:refused, reason}` for reading `member_id`'s payment handles."
  def payment_verdict(viewer, member_id) do
    member_id = normalize_member_id(member_id)

    with {:ok, build, vid} <- on_event(viewer, member_id) do
      case Autogenesis.SettleUp.relation(build, vid, member_id) do
        :related -> :ok
        :unrelated -> {:refused, "not_in_settle_up"}
        :underivable -> standing_verdict(build, vid, member_id)
      end
    end
  end

  @doc "`:ok` or `{:refused, reason}` for reading `member_id`'s contact channels."
  def contact_verdict(viewer, member_id) do
    member_id = normalize_member_id(member_id)

    with {:ok, build, vid} <- on_event(viewer, member_id) do
      standing_verdict(build, vid, member_id)
    end
  end

  @doc """
  The member's payment destinations (%{"venmo" => …}), or `%{}` unless
  `payment_verdict/2` says yes. Used ONLY to build a deep link in a
  `pay_member` / `request_from_member` effect — never returned as a facet value.
  """
  def payment_target(viewer, member_id) do
    case resolve_payment(viewer, member_id) do
      {:ok, handles} -> handles
      _ -> %{}
    end
  end

  @doc "`{:ok, handles}` or `{:refused, reason}` – the verdict and the value in one read."
  def resolve_payment(viewer, member_id) do
    member_id = normalize_member_id(member_id)

    with :ok <- payment_verdict(viewer, member_id) do
      case load_subject(viewer, member_id) do
        {:user, u, _} -> {:ok, User.payments(u)}
        _ -> {:ok, %{}}
      end
    end
  end

  @doc "`{:ok, channels}` or `{:refused, reason}` – the verdict and the value in one read."
  def resolve_contact(viewer, member_id) do
    member_id = normalize_member_id(member_id)

    with :ok <- contact_verdict(viewer, member_id) do
      case load_subject(viewer, member_id) do
        # WHO MAY SEE MY EMAIL (owner, Sep 20 2026). A signed-in person never
        # gave their address to this event - Mimi already had it - so who sees
        # it is their decision and not the event's. This was the one surface
        # that handed it out anyway: `standing_verdict/3` asks only that both
        # people are full members and the list is visible, which one RSVP
        # satisfies. It is also the gate `SettleUp` had to replace on the
        # PAYMENT side for exactly that reason.
        {:user, u, _} ->
          if sees_email?(viewer, u), do: {:ok, drop_blank(%{"email" => u.email})}, else: {:refused, "contact_private"}

        # A LINK GUEST IS NOT GOVERNED BY THE SETTING. They have to give an
        # email or phone to engage with the event at all, so handing it over IS
        # giving it to the host - concealing it afterwards would be theatre,
        # and it is the host's list.
        {:guest, p} ->
          {:ok, drop_blank(%{"email" => p.email, "phone" => p.phone})}

        _ ->
          {:ok, %{}}
      end
    end
  end

  # "everyone" | "friends" (default) | "nobody". A viewer with no account is
  # never a friend, so they only ever see an "everyone" address.
  defp sees_email?(viewer, %Autogenesis.Accounts.User{} = subject) do
    case subject.contact_visibility do
      "everyone" ->
        true

      "nobody" ->
        false

      # Anything else, including a value from before the column existed, reads
      # as the default rather than as "open" - the safe direction for a field
      # whose whole job is to keep something back.
      _ ->
        case viewer["caller_id"] || viewer[:caller_id] do
          uid when is_integer(uid) -> match?({:accepted, _}, Autogenesis.Social.relationship_status(uid, subject.id))
          _ -> false
        end
    end
  rescue
    _ -> false
  end

  @doc """
  The member's contact channels (%{"email" => …, "phone" => …}), or `%{}`
  unless `contact_verdict/2` says yes. Used ONLY to build a `contact_member`
  deep link (mailto:/tel:/sms:), never returned as a facet.
  """
  def contact_target(viewer, member_id) do
    case resolve_contact(viewer, member_id) do
      {:ok, channels} -> channels
      _ -> %{}
    end
  end

  @doc """
  The member's display name (non-sensitive) for a capability UI, or "". A
  name is what the guest list already shows, so it follows the list gate
  rather than the member-only one.
  """
  def display_name(viewer, member_id) do
    member_id = normalize_member_id(member_id)

    if capability_allowed?(viewer, member_id) do
      facet_value(load_subject(viewer, member_id), "name")
    else
      ""
    end
  end

  @doc "True if the viewer may reach this member: both on the event, and the list shows them."
  def can_reach?(viewer, member_id), do: capability_allowed?(viewer, member_id)

  # Both on this build's list, and the caller may see the other person there.
  defp capability_allowed?(viewer, member_id) do
    match?({:ok, _, _}, on_event(viewer, normalize_member_id(member_id))) and
      list_shows?(viewer, normalize_member_id(member_id))
  end

  defp list_shows?(viewer, member_id) do
    case Autogenesis.Sandbox.get_build(build_id(viewer)) do
      nil ->
        false

      build ->
        Autogenesis.GuestPrivacy.list_allowed?(build, viewer_id(viewer)) or
          Autogenesis.GuestPrivacy.host?(build, member_id)
    end
  rescue
    _ -> false
  end

  # Both people are on this build's list at all (any source), and the build is
  # real. {:ok, build, viewer_id} | {:refused, reason}.
  defp on_event(viewer, member_id) do
    vid = viewer_id(viewer)

    with bid when not is_nil(bid) <- build_id(viewer),
         %Autogenesis.Sandbox.Build{} = build <- Autogenesis.Sandbox.get_build(bid),
         true <- member_of?(bid, vid) and member_of?(bid, member_id) do
      {:ok, build, vid}
    else
      _ -> {:refused, "not_on_event"}
    end
  rescue
    _ -> {:refused, "not_on_event"}
  end

  defp standing_verdict(build, vid, member_id) do
    cond do
      not (full_on?(build, vid) and full_on?(build, member_id)) ->
        {:refused, "link_only"}

      not (Autogenesis.GuestPrivacy.list_allowed?(build, vid) or
               Autogenesis.GuestPrivacy.host?(build, member_id)) ->
        {:refused, "list_hidden"}

      true ->
        :ok
    end
  end

  defp full_on?(build, id) when is_integer(id), do: Autogenesis.Sandbox.full_member?(build, id)
  defp full_on?(build, id) when is_binary(id), do: Autogenesis.Participants.full?(build.id, id)
  defp full_on?(_build, _id), do: false

  # JSON TYPE SEAM — an account id that has round-tripped through the client
  # comes back as a DIGIT STRING: list_members deliberately ships
  # `"user_id" => to_string(uid)` so account ids and participant tokens share
  # one key shape, a MemberPicker stores that string in $local, and a
  # collection record stamps it into row data. CapabilityPolicy's
  # "cross-type ids are never equal" rule governs COMPARING two ids; here we
  # are RESOLVING a reference, so a digit-only binary that names a real
  # account is re-typed to the integer id before subject loading and
  # authorization. Fallback keeps the (astronomically unlikely — tokens are
  # 22 url-safe base64 chars) purely-numeric guest token correct: when no
  # such user exists the original binary flows through to the participant
  # space untouched.
  @doc """
  The JSON type seam, public because a DOOR has to normalize an id the same
  way the projection behind it does. See the note above: a digit string that
  names a real account is re-typed before authorization, and a gate that
  skipped that would refuse a friend whose id arrived from the client.
  """
  def normalize_member_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} when n > 0 ->
        if Repo.exists?(from(u in User, where: u.id == ^n)), do: n, else: id

      _ ->
        id
    end
  end

  def normalize_member_id(id), do: id

  defp member_of?(bid, id) when is_integer(id), do: Autogenesis.Sandbox.member?(bid, id)
  defp member_of?(bid, id) when is_binary(id), do: Autogenesis.Participants.exists?(bid, id)
  defp member_of?(_bid, _id), do: false

  defp viewer_id(%{} = v), do: v["caller_id"] || v[:caller_id] || v["id"] || v[:id]
  defp viewer_id(id) when is_integer(id) or is_binary(id), do: id
  defp viewer_id(_), do: nil

  defp drop_blank(map) do
    for {k, v} <- map, is_binary(v) and v != "", into: %{}, do: {k, v}
  end

  # ====================================================================
  # INTERNAL
  # ====================================================================

  defp project_from(viewer, member_id, subject, facet) when is_binary(facet) do
    project_facet(viewer, member_id, subject, facet)
  end

  defp project_from(viewer, member_id, subject, facets) when is_list(facets) do
    for facet <- facets, into: %{} do
      {facet, project_facet(viewer, member_id, subject, facet)}
    end
  end

  defp project_from(viewer, member_id, subject, group) when is_atom(group) do
    for facet <- CapabilityPolicy.facets_in_group(group), into: %{} do
      {facet, project_facet(viewer, member_id, subject, facet)}
    end
  end

  defp project_facet(viewer, member_id, subject, facet) do
    if CapabilityPolicy.can_view?(viewer, member_id, facet) do
      facet_value(subject, facet)
    else
      ""
    end
  end

  # ---- subject loading ----

  defp load_subject(_viewer, member_id) when is_integer(member_id) do
    case Repo.get(User, member_id) do
      %User{} = u -> user_subject(u)
      _ -> :none
    end
  end

  defp load_subject(viewer, member_id) when is_binary(member_id) do
    case Autogenesis.Participants.get(build_id(viewer), member_id) do
      %{} = p -> {:guest, p}
      _ -> :none
    end
  end

  defp load_subject(_viewer, _), do: :none

  defp preload_users(ids) do
    int_ids = Enum.filter(ids, &is_integer/1)

    case int_ids do
      [] ->
        %{}

      _ ->
        from(u in User, where: u.id in ^int_ids)
        |> Repo.all()
        |> Map.new(fn u -> {u.id, u} end)
    end
  end

  defp subject_for(_viewer, member_id, users) when is_integer(member_id) do
    case Map.get(users, member_id) do
      %User{} = u -> user_subject(u)
      _ -> :none
    end
  end

  defp subject_for(viewer, member_id, _users), do: load_subject(viewer, member_id)

  # Precompute the locale/time facet map once so a group projection doesn't
  # rebuild it per facet. Timezone is stored-only (a member's PUBLISHED zone).
  defp user_subject(%User{} = u) do
    loc =
      Locale.display_facets(
        stored_locale: User.locale(u),
        stored_timezone: User.timezone(u)
      )

    {:user, u, loc}
  end

  # ---- facet values ----

  defp facet_value({:user, u, loc}, facet) do
    cond do
      facet == "name" -> User.signature_name(u)
      facet == "avatar" -> u.profile_icon_emoji || u.profile_icon_url || ""
      facet == "pronouns" -> User.pronouns(u)
      facet == "language" -> u.content_language || "en"
      facet in @locale_facets -> Map.get(loc, facet, "")
      facet in User.social_fields() -> Map.get(User.socials(u), facet, "")
      true -> ""
    end
  end

  defp facet_value({:guest, p}, "name"), do: guest_name(p)
  defp facet_value({:guest, _p}, _facet), do: ""
  defp facet_value(:none, _facet), do: ""

  defp guest_name(%{signature_name: n}) when is_binary(n) and n != "", do: n
  defp guest_name(%{name: n}) when is_binary(n) and n != "", do: n
  defp guest_name(_), do: "Guest"

  defp build_id(%{} = v), do: v["build_id"] || v[:build_id]
  defp build_id(_), do: nil
end
