defmodule Autogenesis.Accounts.User do
  use Ecto.Schema
  import Ecto.Changeset

  schema "users" do
    field :email, :string
    field :password, :string, virtual: true, redact: true
    field :hashed_password, :string, redact: true
    field :confirmed_at, :utc_datetime
    field :authenticated_at, :utc_datetime, virtual: true
    field :username, :string
    # TEAMS-PLAN §2: "person", or "team" – a host account nobody signs in to,
    # kept so a team's address, page, brand, looks, places and followers run
    # through the same machinery a person's do (`Autogenesis.Teams`).
    # `retired_at` is a deleted team whose address stays reserved.
    field :kind, :string, default: "person"
    field :retired_at, :utc_datetime
    field :profile_icon_emoji, :string
    field :profile_icon_url, :string
    field :signature_name, :string
    field :signature_font, :string
    field :hide_email_from_others, :boolean, default: false
    # DARK MODE (HOUSE-PALETTE-PLAN): the account's look for the platform's
    # own screens, on every device. Never an event's – events keep theirs.
    field :dark_mode, :boolean, default: false
    # WHO MAY SEE MY CONTACT (owner, Sep 20 2026) - "everyone" | "friends" |
    # "nobody", read by `Accounts.MemberProfile.resolve_contact/2`.
    #
    # An account holder can land on an open event where the host does not know
    # them and they do not know the room. They never gave their address to that
    # event - Mimi already had it - so who sees it is theirs to decide.
    # `hide_email_from_others` could only say everybody or nobody, and the
    # middle answer is the one people want; `Autogenesis.Social` is a real
    # mutual graph, so "friends" is a fact and not a guess.
    #
    # A LINK GUEST IS NOT GOVERNED BY THIS and must not be: they have to give an
    # email or phone to engage with the event at all, and handing it over IS
    # giving it to the host.
    field :contact_visibility, :string, default: "friends"
    # Platform-wide content language (ISO 639-1, default "en"): the person's
    # `language` primitive, read by pages as $profile.owner.language.
    field :content_language, :string, default: "en"
    # CAPABILITY LAYER (Phase 2 — locale & time).
    #   locale   — BCP-47 ("en-US"). Drives FORMATTING; all of currency/units/
    #              date-time/first-day are DERIVED from it (Autogenesis.Locale),
    #              never stored. May disagree with content_language by design.
    #   timezone — IANA ("America/New_York"). The PUBLISHED facet other members
    #              resolve; the viewer's own clock uses live session coords.
    # Both nil until set → derivation falls back to the session country.
    field :locale, :string
    field :timezone, :string
    field :seen_first_build_hint, :boolean, default: false
    field :seen_home_tour, :boolean, default: false
    # Per-category notification mutes for the Timeline feed: %{"category" => bool},
    # absent/true = shown, false = muted. Categories: app_alerts, social,
    # friend_requests, community, milestones, friends_memories (a friend's
    # public memory, PUBLIC-MEMORIES-PLAN).
    field :notification_prefs, :map, default: %{}
    # PROFILE PRIMITIVES (Phase 3): the socials/handles registry —
    # %{"venmo" => "raf-m", "instagram" => "...", ...}. Only @social_fields
    # keys persist; blanks are dropped. Read by builds through the owner-fill
    # ($profile.owner.<field>) and caller-stamp ($context.caller_<field>)
    # primitives — never via hand-built inputs.
    field :socials, :map, default: %{}
    # CAPABILITY LAYER (Phase 3): identity group. Sanitized map, only
    # @identity_fields keys persist. v1 = %{"pronouns" => "they/them"}. Read via
    # owner-fill ($profile.owner.pronouns) / caller-stamp ($context.caller_pronouns)
    # / (Phase 4) $member.<ref>.pronouns — never a hand-built input.
    field :identity, :map, default: %{}
    # BRAND (owner, Sep 22 2026) – the host's logo (and a dark-background
    # version), their colours, and whether new events start in them.
    # `Autogenesis.Brand.normalize/1` is the only thing that decides its keys;
    # read through `Brand.get/1`, owner-fill `$profile.owner.logo`.
    field :brand, :map, default: %{}
    # CAPABILITY LAYER (Phase 5): payment destinations (%{"venmo" => "raf-m", …}).
    # A MEMBER's handle is :mediated — reachable only via pay_member/request_from_member,
    # never a readable value. The OWNER's outbound tip handle stays public-fill.
    field :payments, :map, default: %{}
    # CARE-PLAN §1: dietary + access needs — the slow-changing fact an event
    # takes care of. Closed vocabulary (Autogenesis.Needs); :mediated —
    # hosts of events you answer see it, nobody else; the RSVP step prefills
    # from here and "Remember for next time" writes back.
    field :needs, :map, default: %{}
    # SEND-PLAN §1 / UX-AUDIT-7 M3 — WHAT THIS PERSON ALWAYS DOES AS A HOST,
    # as opposed to everything above it, which is what they are as a guest.
    # `%{"invite" => ["email", "phone"]}` today; the rest of "My usual setup"
    # lands here rather than becoming a column per preference. Written only
    # through `Autogenesis.SendChannels` and deliberately absent from
    # `profile_changeset`: it is not a profile field a form posts.
    field :host_defaults, :map, default: %{}
    # COLD-START-PLAN §1: the occasion set this person's rail was prefilled
    # with — %{"country", "stamped_at", "rows"}. Written ONLY through
    # home_occasions_changeset (Autogenesis.Occasions) and deliberately absent
    # from profile_changeset: what a rail was prefilled with is the platform's
    # write, and the only thing a person does to it is delete a row.
    #
    # NO DEFAULT, because nil is meaningful: nil = never stamped (try again
    # once a country is known), %{"rows" => []} = stamped and empty, which is
    # the settled answer for a country the occasion table cannot speak to.
    field :home_occasions, :map
    # SHELL-PLAN §4 — when this person last opened the memories grid. The
    # memories door badges on what has arrived since; nil = never opened it,
    # which earns no badge rather than one counting their whole history.
    # Platform-written only (Accounts.mark_memories_seen/1); deliberately out
    # of profile_changeset, like home_occasions above.
    field :memories_seen_at, :utc_datetime
    # REACH: the last time this address hard-failed, and why. Platform-write
    # only (never cast), and cleared by email_changeset/3 below — a failure is
    # a fact about ONE address.
    field :email_failed_at, :utc_datetime
    field :email_failed_reason, :string

    timestamps(type: :utc_datetime)
  end

  # WHO MAY SEE MY EMAIL - see `contact_visibility_options/0` below.
  @contact_visibility ~w(everyone friends nobody)

  @doc """
  A user changeset for registering or changing the email.
  """
  def email_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:email])
    # The one spelling an address is stored under (`UserEmail.normalize/1`):
    # every lookup lowercases what it is given, so a row stored as typed was
    # unreachable by its own owner's magic link.
    |> update_change(:email, &Autogenesis.Accounts.UserEmail.normalize/1)
    |> validate_email(opts)
    |> clear_email_failure()
  end

  # A recorded failure belongs to the address that failed. Changing the
  # address clears it, or somebody who fixes a typo stays marked unreachable
  # for ever and the manager quietly stops writing to them.
  defp clear_email_failure(changeset) do
    case get_change(changeset, :email) do
      nil -> changeset
      _ -> changeset |> put_change(:email_failed_at, nil) |> put_change(:email_failed_reason, nil)
    end
  end

  defp validate_email(changeset, opts) do
    changeset =
      changeset
      |> validate_required([:email])
      |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/,
        message: "must have the @ sign and no spaces"
      )
      |> validate_length(:email, max: 160)

    if Keyword.get(opts, :validate_unique, true) do
      changeset
      |> unsafe_validate_unique(:email, Autogenesis.Repo)
      |> unique_constraint(:email)
      |> validate_email_changed()
    else
      changeset
    end
  end

  defp validate_email_changed(changeset) do
    if get_field(changeset, :email) && get_change(changeset, :email) == nil do
      add_error(changeset, :email, "did not change")
    else
      changeset
    end
  end

  @doc """
  Confirms the account by setting `confirmed_at`.
  """
  def confirm_changeset(user) do
    now = DateTime.utc_now(:second)
    change(user, confirmed_at: now)
  end

  # =====================================================================
  # PASSWORD (optional, alongside magic links)
  # =====================================================================
  @doc """
  A changeset for setting/changing a user's password. Hashes with Pbkdf2.

  Options:
    * `:hash_password` - hashes the password (default true). Set false to only
      validate without hashing (e.g. for early form feedback).
  """
  def password_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:password])
    |> validate_password(opts)
  end

  defp validate_password(changeset, opts) do
    changeset
    |> validate_required([:password])
    |> validate_length(:password, min: 8, max: 72)
    |> maybe_hash_password(opts)
  end

  defp maybe_hash_password(changeset, opts) do
    hash? = Keyword.get(opts, :hash_password, true)
    password = get_change(changeset, :password)

    if hash? && password && changeset.valid? do
      changeset
      |> put_change(:hashed_password, Pbkdf2.hash_pwd_salt(password))
      |> delete_change(:password)
    else
      changeset
    end
  end

  @doc """
  Verifies a plaintext password against the stored hash.

  Runs a dummy verification when there is no hash so the response time does not
  reveal whether an account has a password set (timing-attack resistance).
  """
  def valid_password?(%__MODULE__{hashed_password: hashed_password}, password)
      when is_binary(hashed_password) and byte_size(password) > 0 do
    Pbkdf2.verify_pass(password, hashed_password)
  end

  def valid_password?(_user, _password) do
    Pbkdf2.no_user_verify()
    false
  end

  # =====================================================================
  # PROFILE SETTINGS & VALIDATION
  # =====================================================================
  def profile_changeset(user, attrs) do
    user
    |> cast(attrs, [
      :username,
      :profile_icon_emoji,
      :profile_icon_url,
      :signature_name,
      :signature_font,
      :hide_email_from_others,
      :dark_mode,
      :contact_visibility,
      :notification_prefs,
      :socials,
      :identity,
      :payments,
      :needs,
      :content_language,
      :locale,
      :timezone,
      :brand
    ])
    |> validate_username()
    |> validate_signature()
    |> validate_profile_icon()
    |> normalize_content_language()
    |> normalize_locale_timezone()
    |> sanitize_socials()
    |> sanitize_identity()
    |> sanitize_payments()
    |> sanitize_needs()
    |> sanitize_brand()
    # An unknown value would fall through to the DB's check constraint as a
    # 500; a bad string from a client is an invalid field, not a crash.
    |> validate_inclusion(:contact_visibility, @contact_visibility)
    |> unique_constraint(:username, name: :users_username_lower_unique_idx)
  end

  @doc "A user's sanitized needs map (%{} when unset)."
  def needs(%__MODULE__{needs: n}) when is_map(n), do: Autogenesis.Needs.normalize(n)
  def needs(_), do: %{}

  @doc """
  COLD-START-PLAN §1 — the ONLY write path for the stamped occasion set.
  Autogenesis.Occasions owns it; nothing a client sends reaches this column.
  """
  def home_occasions_changeset(user, attrs) do
    cast(user, attrs, [:home_occasions])
  end

  # The whole map is replaced on every write: a client sends the brand it
  # wants, and `Brand.normalize/1` keeps only what may be stored.
  defp sanitize_brand(changeset) do
    case get_change(changeset, :brand) do
      m when is_map(m) -> put_change(changeset, :brand, Autogenesis.Brand.normalize(m))
      nil -> changeset
      _ -> put_change(changeset, :brand, %{})
    end
  end

  defp sanitize_needs(changeset) do
    case get_change(changeset, :needs) do
      m when is_map(m) -> put_change(changeset, :needs, Autogenesis.Needs.normalize(m))
      _ -> changeset
    end
  end

  # =====================================================================
  # SOCIALS REGISTRY (Phase 3 profile primitives)
  # =====================================================================
  # The closed-but-growable field list. Adding a platform here is the whole
  # registration: the changeset accepts it, serialize_profile ships it, and
  # the owner-fill / caller-stamp primitives resolve it.
  @doc """
  WHO MAY SEE THIS PERSON'S EMAIL, in order of openness.

    * `"everyone"` – anybody on an event they are both on
    * `"friends"`  – only an accepted friend (`Autogenesis.Social`), the default
    * `"nobody"`   – no one; Mimi still reaches them, nobody is handed the address

  Read by `Accounts.MemberProfile.resolve_contact/2` (the event surfaces) and by
  `Social.email_match/2` (people search). It governs ACCOUNTS only: a link guest
  has to give an email or phone to engage with an event at all, and handing it
  over is giving it to the host.
  """
  def contact_visibility_options, do: @contact_visibility

  @social_fields ~w(venmo cashapp instagram twitter tiktok linkedin)

  @doc "The platform socials registry (for tooling, serializers, doctrine)."
  def social_fields, do: @social_fields

  # CAPABILITY LAYER (Phase 3): the identity registry — closed-but-growable, same
  # discipline as socials. v1 is pronouns only (name/avatar are their own columns).
  @identity_fields ~w(pronouns)

  @doc "The platform identity registry (for the validator, serializers, doctrine)."
  def identity_fields, do: @identity_fields

  @doc "A user's sanitized identity map (%{} when unset)."
  def identity(%__MODULE__{identity: i}) when is_map(i), do: i
  def identity(_), do: %{}

  @doc "A user's pronouns, or \"\" when unset."
  def pronouns(%__MODULE__{} = user), do: Map.get(identity(user), "pronouns", "")
  def pronouns(_), do: ""

  # CAPABILITY LAYER (Phase 5): the payments registry (mediated destinations).
  @payment_fields ~w(venmo cashapp paypal)

  @doc "The platform payments registry (for the validator, serializers, doctrine)."
  def payment_fields, do: @payment_fields

  @doc """
  A user's payment destinations (%{} when unset). Back-compat: MERGES the legacy
  `socials` venmo/cashapp under the explicit `payments` map (explicit wins), so
  existing owner tip links keep resolving with no data migration and no field can
  be silently dropped mid-transition.
  """
  def payments(%__MODULE__{} = user) do
    legacy = Map.take(socials(user), ["venmo", "cashapp"])
    explicit = case user.payments do
      p when is_map(p) -> p
      _ -> %{}
    end

    Map.merge(legacy, explicit)
  end

  def payments(_), do: %{}

  @doc "A user's sanitized socials map (%{} when unset)."
  def socials(%__MODULE__{socials: s}) when is_map(s), do: s
  def socials(_), do: %{}

  @doc "A user's stored BCP-47 locale, or nil (falls back to session-derived)."
  def locale(%__MODULE__{locale: l}) when is_binary(l) and l != "", do: l
  def locale(_), do: nil

  @doc "A user's stored IANA timezone, or nil (published facet; nil → seeded)."
  def timezone(%__MODULE__{timezone: tz}) when is_binary(tz) and tz != "", do: tz
  def timezone(_), do: nil

  # Coerce whatever the client sent for content_language into a supported ISO
  # 639-1 code (defaults to "en"), so every reader of the `language` primitive
  # sees a real code. Only touches the field when the client actually changed it.
  defp normalize_content_language(changeset) do
    case get_change(changeset, :content_language) do
      lang when is_binary(lang) ->
        put_change(changeset, :content_language, Autogenesis.Language.normalize(lang))

      _ ->
        changeset
    end
  end

  # Locale (BCP-47) and timezone (IANA): trim; blank → nil (clears back to
  # session-derived default). Timezone is accepted only when it looks IANA-ish
  # (a "Region/City" form) so a device abbreviation ("EST") can't poison the
  # published facet; a bad value clears rather than errors (settings, not a form).
  defp normalize_locale_timezone(changeset) do
    changeset
    |> update_change(:locale, &blank_to_nil/1)
    |> update_change(:timezone, fn tz ->
      case blank_to_nil(tz) do
        t when is_binary(t) -> if String.contains?(t, "/"), do: t, else: nil
        _ -> nil
      end
    end)
  end

  defp blank_to_nil(v) when is_binary(v) do
    case String.trim(v) do
      "" -> nil
      s -> s
    end
  end

  defp blank_to_nil(_), do: nil

  # Keep only registry keys; trim, strip a leading '@' (people paste handles
  # both ways), drop blanks, cap length. Unknown keys are silently dropped so
  # a stale client can never grow the stored shape.
  defp sanitize_socials(changeset) do
    case get_change(changeset, :socials) do
      m when is_map(m) ->
        clean =
          for {k, v} <- m,
              key = to_string(k),
              key in @social_fields,
              handle = sanitize_handle(v),
              handle != "",
              into: %{} do
            {key, handle}
          end

        put_change(changeset, :socials, clean)

      _ ->
        changeset
    end
  end

  defp sanitize_handle(v) when is_binary(v) do
    v
    |> String.trim()
    |> String.trim_leading("@")
    |> String.slice(0, 120)
  end

  defp sanitize_handle(_), do: ""

  # Identity group (Phase 3): keep only @identity_fields keys, trim, drop blanks,
  # cap length. Same closed-but-growable discipline as socials.
  defp sanitize_identity(changeset) do
    case get_change(changeset, :identity) do
      m when is_map(m) ->
        clean =
          for {k, v} <- m,
              key = to_string(k),
              key in @identity_fields,
              val = sanitize_identity_value(v),
              val != "",
              into: %{} do
            {key, val}
          end

        put_change(changeset, :identity, clean)

      _ ->
        changeset
    end
  end

  defp sanitize_identity_value(v) when is_binary(v), do: v |> String.trim() |> String.slice(0, 40)
  defp sanitize_identity_value(_), do: ""

  # Payments group (Phase 5): keep only @payment_fields keys, sanitize like a
  # social handle (trim, strip a leading '@', drop blanks, cap length).
  defp sanitize_payments(changeset) do
    case get_change(changeset, :payments) do
      m when is_map(m) ->
        clean =
          for {k, v} <- m,
              key = to_string(k),
              key in @payment_fields,
              handle = sanitize_handle(v),
              handle != "",
              into: %{} do
            {key, handle}
          end

        put_change(changeset, :payments, clean)

      _ ->
        changeset
    end
  end

  defp validate_username(changeset) do
    case get_change(changeset, :username) do
      nil -> changeset
      "" -> put_change(changeset, :username, nil)
      username when is_binary(username) ->
        changeset
        |> validate_length(:username, min: 3, max: 30)
        |> validate_format(:username, ~r/^[a-zA-Z0-9_]+$/,
          message: "may only contain letters, numbers, and underscores"
        )
        |> maybe_lowercase_check_reserved()
    end
  end

  # A handle is the first segment of a public profile and its event links.
  # Keep the web app's Config.reservedHandles in sync with these routes.
  @reserved_usernames ~w(admin root system support help anthropic claude null undefined
    share files auth verify maps privacy legal icons assets api dev webhooks canvaskit
    public mimi www app apps settings login logout signup events event invite
    agents agent oauth mcp socket fonts exports embed __event_head)

  def reserved_username?(username) when is_binary(username), do: String.downcase(username) in @reserved_usernames

  defp maybe_lowercase_check_reserved(changeset) do
    case get_change(changeset, :username) do
      nil -> changeset
      username ->
        if reserved_username?(username) do
          add_error(changeset, :username, "is reserved")
        else
          changeset
        end
    end
  end

  defp validate_profile_icon(changeset) do
    changeset |> validate_emoji() |> validate_icon_url()
  end

  defp validate_signature(changeset) do
    changeset
    |> normalize_blank(:signature_name)
    |> normalize_blank(:signature_font)
    |> validate_length(:signature_name, max: 40)
    |> validate_length(:signature_font, max: 80)
  end

  defp normalize_blank(changeset, field) do
    case get_change(changeset, field) do
      "" -> put_change(changeset, field, nil)
      value when is_binary(value) -> put_change(changeset, field, String.trim(value))
      _ -> changeset
    end
  end

  defp validate_emoji(changeset) do
    case get_change(changeset, :profile_icon_emoji) do
      nil -> changeset
      "" -> put_change(changeset, :profile_icon_emoji, nil)
      emoji when is_binary(emoji) ->
        if byte_size(emoji) > 64 do
          add_error(changeset, :profile_icon_emoji, "is too long")
        else
          changeset
        end
    end
  end

  defp validate_icon_url(changeset) do
    case get_change(changeset, :profile_icon_url) do
      nil -> changeset
      "" -> put_change(changeset, :profile_icon_url, nil)
      url when is_binary(url) ->
        cond do
          not String.starts_with?(url, "https://") ->
            add_error(changeset, :profile_icon_url, "must be https")
          String.length(url) > 500 ->
            add_error(changeset, :profile_icon_url, "is too long")
          true ->
            changeset
        end
    end
  end

  # =====================================================================
  # PUBLIC GETTERS
  # =====================================================================
  # NEVER THE EMAIL (Sep 2026). Both used to fall back to the address's local
  # part, so a person with no username who had asked to keep their address
  # private was shown as "rafael.molina" on every card, chat line and roster
  # other people saw — half the address, handed out by the one toggle meant to
  # stop it. A name the person chose, else their username, else the neutral
  # fallback below; onboarding asks for a name (`has_display_name`), so the
  # fallback is the exception and never a leak.
  @fallback_name "Mimi user"

  @doc "What a person with no name and no username is called."
  def fallback_name, do: @fallback_name

  def display_handle(%__MODULE__{username: u}) when is_binary(u) and u != "", do: u
  def display_handle(%__MODULE__{signature_name: n}) when is_binary(n) and n != "", do: n
  def display_handle(_), do: @fallback_name

  def signature_name(%__MODULE__{signature_name: n}) when is_binary(n) and n != "", do: n
  def signature_name(%__MODULE__{} = user), do: display_handle(user)

end
