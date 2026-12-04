defmodule Autogenesis.CapabilityPolicy do
  @moduledoc """
  PERSONAL CAPABILITY LAYER — Phase 1 privacy & visibility substrate.

  The governing policy for "may this viewer resolve this person's facet?". This
  module is the LOCK; the facet VALUES are wired per group in later phases (this
  phase is the boundary, not the data). The model never touches this — the
  platform decides visibility server-side, always.

  ## The grid

  A facet (an attribute to READ or a capability to INVOKE) belongs to a GROUP,
  and the group owns a default VISIBILITY SCOPE. `scope_for/2,3` resolves the
  scope; `can_view?/3` is the single yes/no gate that every resolver and mediated
  action runs through (via `Autogenesis.Accounts.MemberProfile`).

  ## Scopes (who may resolve the VALUE)

    * `:private`     — only the subject reading their own
    * `:members`     — accepted members of the build the reference lives in
    * `:connections` — the subject's accepted friends (the `Social` graph)
    * `:circle`      — either of the two above: a friend, OR somebody this
                       viewer has been at an event with (this build, or any).
                       The scope for the things a person PUBLISHES about
                       themselves — their name, their face, their handles —
                       because "we know each other" is what earns those, and
                       neither half alone says it: a friend you have never
                       hosted is still a friend, and the ten people from last
                       night's dinner are not on anybody's friends list
    * `:public`      — anyone, incl. guests
    * `:mediated`    — NEVER a readable value; only reachable via a capability
                       action (a phone number → ContactMember, never a string)
    * `:never`       — renderer-only (device/accessibility); never synced at all

  ## Safe-closed

  Absent policy resolves to the MOST RESTRICTIVE that still functions: an unknown
  facet/group → `:private`. A wrong-open default is a privacy incident; a
  wrong-closed one just shows the app's designed empty state.

  ## Live / frozen

  Reads through this module are LIVE by construction (resolve the reference NOW).
  FROZEN attribution is a separate mechanism — the AST stamps the projected value
  into a record via `value_source` at write time. See the build spec.

  Defaults are fixed in v1 (ratified 2026-07-18) — no per-user overrides.
  """

  alias Autogenesis.Social
  alias Autogenesis.Sandbox
  alias Autogenesis.Participants

  @groups ~w(identity locale socials payments contact permissions device accessibility needs)a
  @scopes ~w(private members connections circle public mediated never)a

  # Facet (string) -> group (atom). Registered so scope_for/group_for resolve;
  # VALUES are wired per group in later phases. Unknown facet -> nil -> :private.
  @facet_group %{
    # identity
    "name" => :identity,
    "avatar" => :identity,
    "pronouns" => :identity,
    # locale / time
    "locale" => :locale,
    "timezone" => :locale,
    "language" => :locale,
    "currency" => :locale,
    "measurement_system" => :locale,
    "date_format" => :locale,
    "time_format" => :locale,
    "first_day_of_week" => :locale,
    # socials (non-payment handles)
    "instagram" => :socials,
    "twitter" => :socials,
    "tiktok" => :socials,
    "linkedin" => :socials,
    # payments (handles as a VALUE are mediated; owner outbound tip is the
    # documented public-fill exception — see @owner_public)
    "venmo" => :payments,
    "cashapp" => :payments,
    "paypal" => :payments,
    # contact
    "email" => :contact,
    "phone" => :contact,
    # needs (CARE-PLAN §1): dietary + access. MEDIATED — never a value another
    # member can bind; reaches hosts only through the RSVP payload's host
    # projection (GuestPrivacy), and the page as counts alone.
    "dietary" => :needs,
    "access" => :needs,
    "needs_note" => :needs,
    # permissions / relationship booleans
    "is_owner" => :permissions,
    "is_member" => :permissions,
    "is_connection" => :permissions,
    "shares_build" => :permissions
  }

  # Group default scope (safe-closed). device/accessibility are renderer-only and
  # never resolve as a synced value -> :never.
  @group_default %{
    # WHAT A PERSON PUBLISHES ABOUT THEMSELVES travels to people they know.
    # Both of these were `:members`, which meant they resolved only against
    # the build a reference lived in — so a friend's name and a friend's
    # Instagram were unreadable anywhere outside an event, and the person
    # sheet that draws them had nothing to draw.
    identity: :circle,
    locale: :members,
    socials: :circle,
    payments: :mediated,
    contact: :mediated,
    permissions: :members,
    device: :never,
    accessibility: :never,
    needs: :mediated
  }

  # Facet-level scope overrides (win over the group default). None in v1.
  @facet_override %{}

  # BRAND (owner, Sep 22 2026): `logo` and `logo_dark` are listed below and in
  # @eager_owner but deliberately NOT in @facet_group. They are facts about a
  # HOST, read only as `$profile.owner.logo`; registering them in a group would
  # advertise `$member.<ref>.logo` in the member-facet doctrine
  # (`MemberProfile.facet_block/0`), a read that has nothing behind it. Absent
  # from the grid, a member read of them resolves safe-closed (:private).
  #
  # Owner-subject public-fill exceptions: the build owner's display facets, socials
  # and outbound tip handle are PUBLIC (the existing owner-fill behaviour behind
  # `$profile.owner.*`). Applies ONLY when the subject IS the owner — never to a
  # member's copy of the same facet.
  @owner_public MapSet.new(
                  ~w(name avatar logo logo_dark language locale instagram twitter tiktok linkedin venmo cashapp paypal)
                )

  # ====================================================================
  # EAGER ALLOWLIST (the join-latency budget AND the privacy boundary)
  # ====================================================================
  # Facets computed once at join and shipped in the context maps. Everything else
  # resolves lazily/mediated when referenced. A `:mediated` facet is NEVER eager
  # (enforced by eager?/2). The four assembly seams consume this constant starting
  # Phase 2 (this phase adds no facet VALUES to the seams).

  @eager_caller ~w(id name avatar pronouns language locale timezone currency
                   measurement_system date_format time_format first_day_of_week
                   is_owner is_member viewer_tier)

  @eager_owner ~w(name avatar logo logo_dark language instagram twitter tiktok linkedin)

  # member: NOTHING — every $member.<ref>.* resolves lazily (Phase 4).
  @eager_member []

  # ====================================================================
  # PUBLIC API
  # ====================================================================

  @doc "The registered facet groups."
  def groups, do: @groups

  @doc "The visibility scopes, most→least restrictive-ish."
  def scopes, do: @scopes

  @doc "The group a facet belongs to, or nil (unknown → treated most-restrictive)."
  def group_for(facet) when is_binary(facet), do: Map.get(@facet_group, facet)
  def group_for(facet) when is_atom(facet) and not is_nil(facet), do: group_for(Atom.to_string(facet))
  def group_for(_), do: nil

  @doc "Every registered facet in a group."
  def facets_in_group(group) when is_atom(group) do
    for {f, g} <- @facet_group, g == group, do: f
  end

  def facets_in_group(_), do: []

  @doc """
  The visibility scope for a facet. `subject` (`:caller` | `:owner` | `:member`,
  default `:member`) selects the owner public-fill exceptions. Safe-closed:
  unknown facet/group → `:private`.
  """
  def scope_for(group, facet), do: scope_for(group, facet, :member)

  def scope_for(_group, facet, :owner) do
    f = to_string(facet)
    if MapSet.member?(@owner_public, f), do: :public, else: base_scope(group_for(f), f)
  end

  def scope_for(group, facet, _subject) do
    f = to_string(facet)
    base_scope(group || group_for(f), f)
  end

  @doc """
  May `viewer` resolve the VALUE of `facet` for subject `subject_member_id`?

  `viewer` is the viewer context: either a bare id, or (preferred) a map carrying
  the viewer id and — for the `:members` scope — the build id. Accepted keys:
  `"caller_id"`/`:caller_id`/`"id"`/`:id` for the id, `"build_id"`/`:build_id`
  for the build. Bare id (int/binary) is accepted for scopes that don't need the
  build.

  `subject_member_id` shares the SAME identity space as `caller_id`: an integer
  account id, or a binary guest/participant token. Cross-type ids never match.

  Safe-closed and never raises. `:mediated` and `:never` always deny (those
  values are unreachable as data by construction).
  """
  def can_view?(viewer, subject_member_id, facet) do
    scope = scope_for(group_for(facet), facet)

    allowed?(scope, viewer, subject_member_id) or
      on_the_list?(scope, facet, viewer, subject_member_id)
  end

  @doc "The eager allowlist for a subject (`:caller` | `:owner` | `:member`)."
  def eager_facets(:caller), do: @eager_caller
  def eager_facets(:owner), do: @eager_owner
  def eager_facets(:member), do: @eager_member
  def eager_facets(_), do: []

  # ====================================================================
  # INTERNAL
  # ====================================================================

  defp base_scope(group, facet) do
    cond do
      Map.has_key?(@facet_override, facet) -> Map.get(@facet_override, facet)
      is_nil(group) -> :private
      true -> Map.get(@group_default, group, :private)
    end
  end

  defp allowed?(:public, _viewer, _subject), do: true
  defp allowed?(:private, viewer, subject), do: same_subject?(viewer, subject)
  defp allowed?(:mediated, _viewer, _subject), do: false
  defp allowed?(:never, _viewer, _subject), do: false

  defp allowed?(:members, viewer, subject) do
    same_subject?(viewer, subject) or both_members?(viewer, subject)
  end

  defp allowed?(:connections, viewer, subject) do
    same_subject?(viewer, subject) or Social.connected?(viewer_id(viewer), subject)
  end

  # CHEAPEST FIRST, and the order is the point rather than tidiness. A page
  # resolving a member reference passes `both_members?` on the build it is
  # already holding, which is the two `exists?` this scope has always cost;
  # the graph lookup and the shared-event query run only for a viewer with no
  # build — which is to say, only on the surfaces outside an event that this
  # scope was added for.
  defp allowed?(:circle, viewer, subject) do
    same_subject?(viewer, subject) or both_members?(viewer, subject) or
      Social.connected?(viewer_id(viewer), subject) or shares_event?(viewer, subject)
  end

  # Defensive: any unrecognized scope denies unless reading self.
  defp allowed?(_scope, viewer, subject), do: same_subject?(viewer, subject)

  # WHO IS ON THIS EVENT, BY NAME (MANUAL-LIFECYCLE-AUDIT F51, Oct 12 2026).
  # The event's people list (`list_members`) shows a viewer every name the
  # guest-list gate admits them to – a signed-in visitor who has not answered
  # yet included, on an event whose list is open. A name read through
  # `$member` has to say the same, or a ballot picked from that very list
  # stores a blank name and every blank merges into one nameless winner.
  # Identity only (a name, a face, pronouns – what the list shows, never a
  # handle), only for somebody who is ON this event, and only to a viewer who
  # has said who THEY are: an account, or a guest who gave their name here. A
  # nameless visitor on the link still sees "Guest" under a photo (the
  # profile rule, `MediaPeopleTest`).
  #
  # `list_allowed` may ride the viewer map, read once for a whole directory
  # (`Access.build_members_directory/2`); otherwise it is read here.
  defp on_the_list?(:circle, facet, viewer, subject) do
    group_for(facet) == :identity and
      case build_id(viewer) do
        nil -> false
        bid -> identified?(viewer_id(viewer), bid) and member_of?(bid, subject) and list_open_to?(viewer, bid)
      end
  end

  defp on_the_list?(_scope, _facet, _viewer, _subject), do: false

  defp identified?(id, _bid) when is_integer(id), do: true
  defp identified?(id, bid) when is_binary(id) and id != "", do: Participants.exists?(bid, id)
  defp identified?(_id, _bid), do: false

  defp list_open_to?(%{} = viewer, bid) do
    case Map.get(viewer, "list_allowed", Map.get(viewer, :list_allowed)) do
      b when is_boolean(b) ->
        b

      _ ->
        case Sandbox.get_build(bid) do
          %{} = build -> Autogenesis.GuestPrivacy.list_allowed?(build, viewer_id(viewer))
          _ -> false
        end
    end
  end

  defp list_open_to?(_viewer, _bid), do: false

  # ACCOUNTS ONLY, deliberately. A guest token belongs to one event and has no
  # standing anywhere else, so "we were at a thing together" is a question only
  # two account holders can answer — and `Sandbox.share_any_build?/2` refuses
  # anything but two integers, which is the same line drawn twice.
  defp shares_event?(viewer, subject) do
    Sandbox.share_any_build?(viewer_id(viewer), subject)
  end

  # Both viewer and subject are accepted members of the viewer's build. Missing
  # build id → safe-closed deny (can't confirm shared membership).
  defp both_members?(viewer, subject) do
    case build_id(viewer) do
      nil -> false
      bid -> member_of?(bid, viewer_id(viewer)) and member_of?(bid, subject)
    end
  end

  # Mirror of builds.ex :: app_member?/2 — integer account vs binary guest token.
  defp member_of?(build_id, id) when is_integer(id), do: Sandbox.member?(build_id, id)
  defp member_of?(build_id, id) when is_binary(id), do: Participants.exists?(build_id, id)
  defp member_of?(_build_id, _id), do: false

  defp same_subject?(viewer, subject), do: same_id?(viewer_id(viewer), subject)

  # Cross-type ids are NEVER equal (account id 5 ≠ guest token "5").
  defp same_id?(a, b) when is_integer(a) and is_integer(b), do: a == b
  defp same_id?(a, b) when is_binary(a) and is_binary(b), do: a == b
  defp same_id?(_, _), do: false

  defp viewer_id(%{} = v),
    do: v["caller_id"] || v[:caller_id] || v["id"] || v[:id]

  defp viewer_id(id) when is_integer(id) or is_binary(id), do: id
  defp viewer_id(_), do: nil

  defp build_id(%{} = v), do: v["build_id"] || v[:build_id]
  defp build_id(_), do: nil
end
