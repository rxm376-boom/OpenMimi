defmodule Autogenesis.Accounts do
  @moduledoc """
  The Accounts context.
  """

  import Ecto.Query, warn: false
  alias Autogenesis.Repo
  require Logger

  alias Autogenesis.Accounts.{User, UserEmail, UserToken, UserNotifier}

  ## Database getters

  @doc """
  Mark the user as having seen the first-build hint. Idempotent — calling
  multiple times is safe (the changeset just no-ops on the second call).
  """
  def mark_first_build_hint_seen(%User{} = user) do
    user
    |> Ecto.Changeset.change(seen_first_build_hint: true)
    |> Repo.update()
  end

  @doc """
  Mark the user as having seen the home welcome tour. Idempotent, account-level
  (survives new devices / browsers, unlike the old SharedPreferences flag).
  """
  def mark_home_tour_seen(%User{} = user) do
    user
    |> Ecto.Changeset.change(seen_home_tour: true)
    |> Repo.update()
  end

  @doc """
  SHELL-PLAN §4 — stamp the moment this person opened the memories grid, and
  return it as an ISO string so the caller replies with what was written
  rather than with what the client guessed.

  Idempotent in the only sense that matters: opening the grid twice leaves the
  badge at zero both times. Every open re-stamps, because "since I last
  looked" is a moving line and the whole point is that it moves.
  """
  def mark_memories_seen(%User{} = user) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    case user |> Ecto.Changeset.change(memories_seen_at: now) |> Repo.update() do
      {:ok, _} -> DateTime.to_iso8601(now)
      _ -> nil
    end
  end

  @doc """
  Update profile fields. Used by the settings screen.

  Returns {:ok, user} or {:error, changeset}. Username uniqueness violations
  surface as a changeset error keyed to :username.
  """
  def update_profile(%User{} = user, attrs) do
    user
    |> User.profile_changeset(attrs)
    |> refuse_held_handle(user.id)
    |> Repo.update()
    |> tap(fn
      {:ok, updated} ->
        record_handle(updated)

        # A CHANGE of a username they had – the one that leaves an old handle
        # behind in links. A first username is handle_minted or a plain set.
        if is_binary(user.username) and user.username != "" and
             is_binary(updated.username) and
             String.downcase(updated.username) != String.downcase(user.username) do
          Autogenesis.Funnel.track("handle_changed", %{user_id: user.id})
        end

      _ ->
        :ok
    end)
  end

  # ADDRESS-PLAN: a handle is part of every event address its holder has
  # handed out, so a name somebody ELSE held is never free again — their old
  # links would open a stranger's events. `user_handles` is that history.
  defp refuse_held_handle(changeset, user_id) do
    case Ecto.Changeset.get_change(changeset, :username) do
      u when is_binary(u) and u != "" ->
        if handle_held_by_other?(u, user_id),
          do: Ecto.Changeset.add_error(changeset, :username, "has already been taken"),
          else: changeset

      _ ->
        changeset
    end
  end

  defp handle_held_by_other?(username, user_id) do
    h = String.downcase(username)

    Repo.exists?(
      from(x in "user_handles", where: x.handle == ^h and x.user_id != ^user_id)
    )
  end

  defp record_handle(%User{id: id, username: u}) when is_binary(u) and u != "" do
    Repo.insert_all(
      "user_handles",
      [%{handle: String.downcase(u), user_id: id, inserted_at: DateTime.utc_now() |> DateTime.truncate(:second)}],
      on_conflict: :nothing
    )

    :ok
  rescue
    _ -> :ok
  end

  defp record_handle(_), do: :ok

  @doc """
  May `user_id` take `username`? Platform route names are reserved. Other
  handles are free when no other account holds them now or ever held them.
  """
  def username_available?(username, user_id) when is_binary(username) do
    h = String.downcase(username)

    not User.reserved_username?(h) and not Repo.exists?(
      from(u in User, where: fragment("lower(?)", u.username) == ^h and u.id != ^user_id)
    ) and not handle_held_by_other?(h, user_id)
  end

  def username_available?(_, _), do: false

  # ===================================================================
  # NOTIFICATION CHANNEL PREFERENCES — per category (my_alerts, app_activity,
  # milestones, social, ...) x per channel (in_app, email, push), stored in
  # notification_prefs[category] as %{"in_app"|"email"|"push" => bool}. A legacy
  # bool value (the old Timeline mute) or an absent key falls back to defaults:
  # every channel on. Push used to default OFF, which silently dropped every
  # push the platform asked for — a person who never opened settings (nearly
  # everybody) got none. REACH (Sep 2026): a message reaches push like any
  # other app's; only the person's own "off" stops it.
  # ===================================================================
  @email_alerts_unsub_salt "account email unsubscribe"

  # Categories split out of another (PRODUCT-FLOW "Switches that do more than
  # they say"): direct messages used to ride "messages", so someone who had
  # muted that is not suddenly pushed DMs.
  @inherits_from %{"direct_messages" => "messages"}

  @doc "Is `channel` muted for `category` for this user?"
  def notification_channel_muted?(%User{notification_prefs: prefs} = user, category, channel)
      when is_map(prefs) and is_binary(category) and is_binary(channel) do
    choice =
      case Map.get(prefs, category) do
        %{} = m -> Map.get(m, channel)
        # A legacy bool (the old Timeline mute) was only ever the in-app list,
        # which is how the app has always read it.
        false when channel == "in_app" -> false
        _ -> nil
      end

    case {choice, Map.get(@inherits_from, category)} do
      {false, _} -> true
      {true, _} -> false
      # Never chosen for this category: a split-off category keeps what the
      # person chose for the one it came out of.
      {_, parent} when is_binary(parent) -> notification_channel_muted?(user, parent, channel)
      _ -> not default_channel_on?(channel)
    end
  end

  def notification_channel_muted?(_, _category, channel), do: not default_channel_on?(channel)

  defp default_channel_on?("in_app"), do: true
  defp default_channel_on?("email"), do: true
  defp default_channel_on?("push"), do: true
  defp default_channel_on?(_), do: false

  @doc "Signed, login-free token for a category-scoped email unsubscribe link."
  def email_unsubscribe_token(%User{id: id}, category) when is_binary(category),
    do: Phoenix.Token.sign(AutogenesisWeb.Endpoint, @email_alerts_unsub_salt, {id, category})

  @doc """
  One-click unsubscribe from a category's alert emails via a signed token. Sets
  notification_prefs[category].email = false. Returns {:ok, user} | :error.
  """
  def unsubscribe_email_alerts(token) when is_binary(token) do
    case Phoenix.Token.verify(AutogenesisWeb.Endpoint, @email_alerts_unsub_salt, token,
           max_age: :infinity
         ) do
      {:ok, {id, category, _build_id}} when is_integer(id) and is_binary(category) ->
        unsubscribe_category(id, category)

      {:ok, {id, category}} when is_integer(id) and is_binary(category) ->
        unsubscribe_category(id, category)

      _ ->
        :error
    end
  end

  def unsubscribe_email_alerts(_), do: :error

  defp unsubscribe_category(id, category) do
    case Repo.get(User, id) do
      nil ->
        :error

      %User{} = user ->
        prefs = user.notification_prefs || %{}

        cat =
          case Map.get(prefs, category) do
            m when is_map(m) -> m
            _ -> %{}
          end

        prefs = Map.put(prefs, category, Map.put(cat, "email", false))
        update_profile(user, %{"notification_prefs" => prefs})
    end
  end

  @doc """
  UX-AUDIT M9: the same link, scoped to ONE event – `{id, category,
  build_id}` – so the page can offer "just this event's chat" before "every
  event's". The unscoped form above still verifies and still means "all".
  """
  def email_unsubscribe_token(%User{id: id}, category, build_id)
      when is_binary(category) and is_integer(build_id),
      do: Phoenix.Token.sign(AutogenesisWeb.Endpoint, @email_alerts_unsub_salt, {id, category, build_id})

  @doc """
  What an alert-unsubscribe token names, without acting on it:
  `{:ok, user, category, build_id | nil}` or `:error`.
  """
  def read_email_unsubscribe(token) when is_binary(token) do
    case Phoenix.Token.verify(AutogenesisWeb.Endpoint, @email_alerts_unsub_salt, token, max_age: :infinity) do
      {:ok, {id, category, build_id}} when is_integer(id) and is_binary(category) and is_integer(build_id) ->
        with %User{} = user <- Repo.get(User, id), do: {:ok, user, category, build_id}, else: (_ -> :error)

      {:ok, {id, category}} when is_integer(id) and is_binary(category) ->
        with %User{} = user <- Repo.get(User, id), do: {:ok, user, category, nil}, else: (_ -> :error)

      _ ->
        :error
    end
  end

  def read_email_unsubscribe(_), do: :error

  @doc """
  Set just the username. Used by the "needs username" popup flow.

  Same return shape as update_profile/2. Separated as a thin wrapper so the
  channel handler for the popup can call it explicitly without exposing the
  fuller profile changeset.
  """
  def set_username(%User{} = user, username) when is_binary(username) do
    update_profile(user, %{"username" => username})
  end

  @doc """
  Check if a user has a username set. The "needs_username" gate uses this
  before permitting publish or friend-request actions.
  """
  def has_username?(%User{username: u}) when is_binary(u) and u != "", do: true
  def has_username?(_), do: false

  @doc """
  Find a user by case-insensitive username. Returns nil if not found.
  Used by friend search and any future @mention features.
  """
  def get_user_by_username(username) when is_binary(username) do
    from(u in User, where: fragment("lower(?)", u.username) == ^String.downcase(username))
    |> Repo.one()
  end

  def get_user_by_username(_), do: nil

  @doc """
  Check whether a username is taken. Used by the settings UI for inline
  availability feedback. Returns boolean.

  Always returns false for nil/empty inputs (treating those as "no
  question being asked").
  """
  def username_taken?(nil), do: false
  def username_taken?(""), do: false

  def username_taken?(username) when is_binary(username) do
    case get_user_by_username(username) do
      nil -> Repo.exists?(from(x in "user_handles", where: x.handle == ^String.downcase(username)))
      _ -> true
    end
  end

  @doc """
  Gets a user by email.

  ## Examples

      iex> get_user_by_email("foo@example.com")
      %User{}

      iex> get_user_by_email("unknown@example.com")
      nil

  """
  def get_user_by_email(email) when is_binary(email) do
    by_primary_email(UserEmail.normalize(email))
  end

  # ONE SPELLING, WHATEVER WAS STORED (Sep 2026). `users.email` was written as
  # typed — `email_changeset/3` never normalised it — so an account made as
  # "Ana@Example.com" was invisible to every lookup that lowercases first
  # (magic link, OAuth, invite resolution, the exact-email people search).
  # Writes normalise now; reads compare `lower(email)` so rows written before
  # that still match, served by `users_lower_email_index`. No data migration:
  # lowercasing in place could collide two legacy rows on the unique index.
  # The exact spelling wins a tie, then the oldest account.
  defp by_primary_email(nil), do: nil

  defp by_primary_email(normalized) do
    from(u in User,
      where: fragment("lower(?)", u.email) == ^normalized,
      order_by: [desc: u.email == ^normalized, asc: u.id],
      limit: 1
    )
    |> Repo.one()
  end

  @doc """
  The user who owns this address, looked up across the WHOLE SET rather than
  the one column — `users.email` plus every address in `user_emails`
  (IDENTITY-PLAN §1).

  This is what invite resolution reads. `Repo.get_by(User, email: ...)` is one
  exact match on one column, and a miss there is what mints a token identity
  beside an account the same person already has.
  """
  def user_by_any_email(email) when is_binary(email) do
    normalized = UserEmail.normalize(email)

    case by_primary_email(normalized) do
      %User{} = user ->
        user

      nil ->
        from(e in UserEmail, where: e.email == ^normalized, select: e.user_id)
        |> Repo.one()
        |> case do
          nil -> nil
          user_id -> Repo.get(User, user_id)
        end
    end
  end

  def user_by_any_email(_), do: nil

  @doc """
  Record that a user has PROVEN CONTROL of an address.

  There are exactly two proofs and both already exist (IDENTITY-PLAN §5): the
  account's own confirmed address, and a claim code the platform mailed
  somewhere and a signed-in person redeemed. A self-typed participant email is
  never one of them.

  Idempotent, and refuses an address another account already holds — invite
  resolution reads this set, so a second owner would silently redirect somebody
  else's invitations.
  """
  def add_verified_email(%User{} = user, email, source \\ "invite_claim") do
    normalized = UserEmail.normalize(email)

    cond do
      is_nil(normalized) or normalized == "" ->
        {:error, :invalid}

      normalized == UserEmail.normalize(user.email) ->
        {:ok, :primary}

      true ->
        case Repo.get_by(UserEmail, email: normalized) do
          %UserEmail{user_id: uid} when uid == user.id ->
            {:ok, :already}

          %UserEmail{} ->
            {:error, :taken}

          nil ->
            %UserEmail{}
            |> UserEmail.changeset(%{
              user_id: user.id,
              email: normalized,
              source: source,
              verified_at: DateTime.utc_now() |> DateTime.truncate(:second)
            })
            |> Repo.insert()
        end
    end
  end

  @doc "Every address this user has proven control of, primary first."
  def verified_emails(%User{} = user) do
    others =
      from(e in UserEmail, where: e.user_id == ^user.id, order_by: e.inserted_at, select: e.email)
      |> Repo.all()

    Enum.uniq([UserEmail.normalize(user.email) | others]) |> Enum.reject(&is_nil/1)
  end

  @doc """
  Gets a user by email and password.

  Returns the user if the password is valid, otherwise nil. Always runs a
  password verification (even when the email is unknown) so timing does not
  leak which emails exist.

  ## Examples

      iex> get_user_by_email_and_password("foo@example.com", "correct password")
      %User{}

      iex> get_user_by_email_and_password("foo@example.com", "invalid password")
      nil

  """
  def get_user_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    user = get_user_by_email(email)
    if User.valid_password?(user, password), do: user
  end

  @doc """
  Sets (or replaces) a user's password. Used to provision accounts that need
  password login, e.g. the App Store / Play Store review account.

  ## Examples

      iex> {:ok, user} = Accounts.get_user_by_email("appreview@mimiapps.com")
      ...> Accounts.set_user_password(user, "a-strong-review-password")
      {:ok, %User{}}
  """
  def set_user_password(%User{} = user, password) when is_binary(password) do
    user
    |> User.password_changeset(%{password: password})
    |> Repo.update()
  end

  @doc """
  Permanently delete an account and data tied to it.

  Several older activity/notification tables intentionally use plain integer
  IDs instead of foreign keys, so they must be removed explicitly before the
  user row deletes owned builds through its database cascade.

  EVERYONE ELSE FIRST (Sep 2026, `Accounts.Removal`): inside the same
  transaction, events other people took part in are handed to a co-host or
  the earliest member, or kept as a memory, and only events nobody else was
  on are left to the cascade; then the person's own additions leave every
  surviving event. After the commit: the new hosts are told, headcounts are
  re-mirrored, and file cleanup is QUEUED as a retried job rather than tried
  once. Returns `{:ok, user}`; `account_deleted` carries the counts.
  """
  def delete_user_account(%User{id: user_id} = user) do
    if steward?(user) do
      {:error, :steward}
    else
      do_delete_user_account(user, user_id)
    end
  end

  defp do_delete_user_account(user, user_id) do
    # Read before the row goes: the FK nilifies video_uploads.user_id.
    video_uids = Autogenesis.Accounts.Removal.video_uids(user_id)
    leaving_name = User.signature_name(user)

    result =
      Repo.transaction(fn ->
        plan = Autogenesis.Accounts.Removal.plan(user_id)
        settled = Autogenesis.Accounts.Removal.settle_owned(user, plan)
        # TEAMS-PLAN §2: a team they own goes to their longest-standing
        # organizer, or is retired when there is nobody else.
        Autogenesis.Teams.account_removed(user.id)
        removed = Autogenesis.Accounts.Removal.remove_contributions(user_id, settled)
        # Before the collaborator rows go with the user: which surviving pages
        # may hold their uploads (the cleanup job keeps what those pages use).
        removed = Map.put(removed, :page_build_ids, Autogenesis.Accounts.Removal.page_build_ids(user_id, settled))

        # Only the events nobody else was on are still theirs; the rest have a
        # new owner and keep their rules, chat, reports and history.
        owned_build_ids = settled.deleted

        Repo.delete_all(
          from(r in "notification_deliveries",
            where: r.user_id == ^user_id or r.build_id in ^owned_build_ids
          )
        )

        Repo.delete_all(
          from(r in "notification_requests",
            where: r.user_id == ^user_id or r.build_id in ^owned_build_ids
          )
        )

        Repo.delete_all(
          from(r in "notification_rules",
            where: r.user_id == ^user_id or r.build_id in ^owned_build_ids
          )
        )

        Repo.delete_all(
          from(r in "dispatch_events",
            where: r.user_id == ^user_id or r.build_id in ^owned_build_ids
          )
        )

        Repo.delete_all(
          from(r in "build_message_reads",
            where: r.user_id == ^user_id or r.build_id in ^owned_build_ids
          )
        )

        Repo.delete_all(
          from(r in "build_messages",
            where: r.user_id == ^user_id or r.build_id in ^owned_build_ids
          )
        )

        Repo.delete_all(
          from(r in "direct_messages",
            where: r.sender_id == ^user_id or r.recipient_id == ^user_id
          )
        )

        Repo.delete_all(
          from(r in "friends",
            where: r.from_user_id == ^user_id or r.to_user_id == ^user_id
          )
        )

        Repo.delete_all(from(r in "device_tokens", where: r.user_id == ^user_id))

        Repo.delete_all(from(r in "auth_attempts", where: r.user_id == ^user_id))

        Repo.delete_all(from(r in "build_events", where: r.owner_id == ^user_id))

        Repo.delete_all(
          from(r in "content_reports",
            where: r.reporter_id == ^user_id or r.build_id in ^owned_build_ids
          )
        )

        Repo.delete_all(from(r in "generation_costs", where: r.build_id in ^owned_build_ids))

        Repo.delete_all(
          from(r in "build_validation_failures", where: r.build_id in ^owned_build_ids)
        )

        Repo.delete_all(from(r in "build_failures", where: r.build_id in ^owned_build_ids))

        {Repo.delete!(user), settled, removed}
      end)

    case result do
      {:ok, {deleted_user, settled, removed}} ->
        after_account_deleted(user_id, leaving_name, settled, removed, video_uids)
        {:ok, deleted_user}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Everything that must not undo a committed deletion by failing: each step
  # rescues on its own, so one failure never stops the next.
  defp after_account_deleted(user_id, leaving_name, settled, removed, video_uids) do
    cleanup =
      try do
        case Autogenesis.Workers.AccountCleanup.enqueue(user_id, video_uids,
               page_build_ids: removed.page_build_ids,
               media_keys: removed.media_keys
             ) do
          {:ok, _job} -> "queued"
          other ->
            Logger.warning("Account #{user_id}: cleanup job not queued: #{inspect(other)}")
            "not_queued"
        end
      rescue
        e ->
          Logger.warning("Account #{user_id}: cleanup job not queued: #{Exception.message(e)}")
          "not_queued"
      end

    # UX-AUDIT-3 H3: an event nobody is hosting any more was called off inside
    # the transaction; now that it is committed, the people on it are told.
    Enum.each(settled.memories, &Autogenesis.Accounts.Removal.tell_called_off/1)

    Enum.each(settled.transferred, fn {build, new_owner_id, _how} ->
      try do
        fresh = Autogenesis.Sandbox.get_build(build.id) || build

        Autogenesis.HostNotify.user(
          new_owner_id,
          fresh,
          "You're the host now – #{leaving_name} closed their Mimi account",
          %{"kind" => "host_transferred", "open" => "event"}
        )

        # The address followed the old host's handle; mint it under the new one.
        Autogenesis.Addresses.event_path(fresh)
      rescue
        e -> Logger.warning("Account #{user_id}: hand-on of #{build.id} not finished: #{Exception.message(e)}")
      end
    end)

    Enum.each(removed.rsvp_build_ids, fn build_id ->
      try do
        case Autogenesis.Sandbox.get_build(build_id) do
          nil -> :ok
          build -> Autogenesis.Rsvps.mirror_headcount(build)
        end
      rescue
        e -> Logger.warning("Account #{user_id}: headcount for #{build_id} not re-mirrored: #{Exception.message(e)}")
      end
    end)

    Autogenesis.Funnel.track("account_deleted", %{
      props: %{
        "events_transferred" => length(settled.transferred),
        "events_to_cohost" => Enum.count(settled.transferred, &match?({_, _, :cohost}, &1)),
        "events_kept_as_memories" => length(settled.memories),
        "events_deleted" => length(settled.deleted),
        "rows_removed" => removed.rows,
        "media_removed" => removed.media,
        "rsvps_removed" => removed.rsvps,
        "likes_removed" => removed.likes,
        "check_ins_removed" => removed.check_ins,
        "videos_queued" => length(video_uids),
        "cleanup" => cleanup
      }
    })
  end

  # ── the steward ─────────────────────────────────────────────────────────
  #
  # The platform's own account for events kept as memories after their host
  # left and nobody could take them over (`Accounts.Removal`). A row, not a
  # nullable owner, because the server reads `owner_id` in ~250 places. It
  # cannot sign in (no password, an address on the reserved `.invalid` TLD
  # that no magic link can reach), is marked undeliverable so nothing is ever
  # mailed to it, never appears in people search, and cannot be deleted.
  @steward_email "steward@mimi-apps.invalid"

  @doc "The steward account's address (never a real inbox)."
  def steward_email, do: @steward_email

  @doc "Is this the steward account?"
  def steward?(%User{email: @steward_email}), do: true
  def steward?(_), do: false

  @doc """
  Is this account id the steward? For the delivery chokepoints, which hold an
  id rather than a row. One primary-key probe; false for anything else.
  """
  def steward_id?(user_id) when is_integer(user_id) do
    Repo.exists?(from(u in User, where: u.id == ^user_id and u.email == ^@steward_email))
  end

  def steward_id?(_), do: false

  @doc "The steward's id, or nil when no event has needed it yet."
  def steward_id do
    Repo.one(from(u in User, where: u.email == ^@steward_email, select: u.id))
  end

  @doc "The steward account, created the first time an event needs it."
  def steward! do
    case Repo.get_by(User, email: @steward_email) do
      %User{} = u ->
        u

      nil ->
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        %User{
          email: @steward_email,
          # A handle of its own, so a kept event's address does not mint one
          # from "Mimi" (reserved) — and nil if somebody already holds it.
          username: if(username_taken?("mimi_memories"), do: nil, else: "mimi_memories"),
          signature_name: "Mimi",
          hide_email_from_others: true,
          email_failed_at: now,
          email_failed_reason: "steward account"
        }
        |> Repo.insert(on_conflict: :nothing)

        Repo.get_by!(User, email: @steward_email)
    end
  end

  @doc """
  Gets a single user.

  Raises `Ecto.NoResultsError` if the User does not exist.

  ## Examples

      iex> get_user!(123)
      %User{}

      iex> get_user!(456)
      ** (Ecto.NoResultsError)

  """
  def get_user!(id) do
    # Inside an Autogenesis.ReadScope caching :user, one read per request —
    # a build join asked for the same account from six helpers. Outside one,
    # unchanged.
    if Autogenesis.ReadScope.active?(:user) do
      case get_user(id) do
        nil -> raise Ecto.NoResultsError, queryable: User
        user -> user
      end
    else
      Repo.get!(User, id)
    end
  end

  @doc "`%{id => user}` for a list of ids — one query for the feed cards."
  def get_users_map([]), do: %{}

  def get_users_map(ids) when is_list(ids) do
    from(u in User, where: u.id in ^ids) |> Repo.all() |> Map.new(&{&1.id, &1})
  end

  @doc """
  Gets a single user, or `nil` if it does not exist.

  Non-raising counterpart to `get_user!/1`. Use this on paths where the acting
  user may have been deleted mid-session (e.g. channel handlers keyed off a
  stateless socket token): a deleted account must degrade gracefully, never
  crash the process with `Ecto.NoResultsError`.
  """
  def get_user(id), do: Autogenesis.ReadScope.fetch({:user, id}, fn -> Repo.get(User, id) end)

  ## User registration

  @doc """
  Registers a new user using only their email.
  """
  def register_user(attrs) do
    %User{}
    |> User.email_changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Registers a brand-new user with an email AND a password (the "sign up with a
  password" flow). The email-uniqueness constraint makes this fail cleanly if an
  account already exists, so callers should check/handle that and never use this
  to overwrite an existing account's password.
  """
  def register_user_with_password(attrs) do
    %User{}
    |> User.email_changeset(attrs)
    |> User.password_changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Logs the user in by magic link.
  Because we removed passwords, we bypass the session fixation check.

  Options:

    * `:self_user_id` — the user id of an already-authenticated caller (from
      the request's bearer token), when there is one. Used to tell a
      REGISTRANT confirming their own email apart from an inbox owner
      claiming a contested, password-squatted account (see
      `secure_contested_account/2`).

  A malformed token (hostile POST straight to /verify with junk Base64) is a
  failed credential like any other — `{:error, :not_found}` — never a raise.
  """
  def login_user_by_magic_link(token, opts \\ []) do
    case UserToken.verify_magic_link_token_query(token) do
      {:ok, query} -> do_login_by_magic_link(query, opts)
      :error -> {:error, :not_found}
    end
  end

  defp do_login_by_magic_link(query, opts) do
    case Repo.one(query) do
      {%User{confirmed_at: nil} = user, _token} ->
        # First confirmation used to run update_user_and_delete_all_tokens,
        # which killed EVERY session the user had — so "verify your email" from
        # settings logged the verifying user out of the very app they were
        # sitting in. Confirming an email is proof of ownership, not a reason
        # to destroy the owner's sessions: we confirm and burn only the
        # outstanding login-token family. (The phx.gen.auth nuke defends a
        # password-registration squatting scenario, but our register flow
        # refuses existing emails and the squatter would still hold the
        # password — session deletion never actually closed that door.)
        case Repo.update(User.confirm_changeset(user)) do
          {:ok, updated_user} ->
            burn_login_tokens(updated_user.id)
            updated_user = secure_contested_account(updated_user, opts)
            {:ok, {updated_user, []}}

          {:error, _} ->
            {:error, :failed_to_confirm}
        end

      # User was already confirmed -> the whole outstanding login-token family
      # is single-use: any successful login burns it. (Codes live in
      # auth_attempts and keep their own lifecycle.)
      {user, token} ->
        Repo.delete!(token)
        burn_login_tokens(user.id)
        {:ok, {user, []}}

      nil ->
        {:error, :not_found}
    end
  end

  ## Settings

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user email.

  See `Autogenesis.Accounts.User.email_changeset/3` for a list of supported options.

  ## Examples

      iex> change_user_email(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_email(user, attrs \\ %{}, opts \\ []) do
    User.email_changeset(user, attrs, opts)
  end

  @doc """
  Returns a changeset for changing the user password.

  ## Examples

      iex> change_user_password(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_password(user, attrs \\ %{}, opts \\ []) do
    User.password_changeset(user, attrs, opts)
  end

  @doc """
  Updates the user password.

  Returns a tuple of the updated user, as well as a list of expired tokens
  (all of the user's other sessions, which the caller disconnects).

  ## Examples

      iex> update_user_password(user, %{password: ...})
      {:ok, {%User{}, [...]}}

      iex> update_user_password(user, %{password: "too short"})
      {:error, %Ecto.Changeset{}}

  """
  def update_user_password(user, attrs) do
    user
    |> User.password_changeset(attrs)
    |> update_user_and_delete_all_tokens()
  end

  ## Session

  @doc """
  Generates a session token.
  """
  def generate_user_session_token(user) do
    {token, user_token} = UserToken.build_session_token(user)
    Repo.insert!(user_token)
    token
  end

  @doc """
  Gets the user with the given signed token.

  If the token is valid `{user, token_inserted_at}` is returned, otherwise `nil` is returned.
  """
  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)
    Repo.one(query)
  end

  @doc ~S"""
  Delivers the update email instructions to the given user.

  ## Examples

      iex> deliver_user_update_email_instructions(user, current_email, &url(~p"/users/settings/confirm-email/#{&1}"))
      {:ok, %{to: ..., body: ...}}

  """
  def deliver_user_update_email_instructions(%User{} = user, current_email, update_email_url_fun)
      when is_function(update_email_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "change:#{current_email}")

    Repo.insert!(user_token)
    UserNotifier.deliver_update_email_instructions(user, update_email_url_fun.(encoded_token))
  end

  @doc """
  Delivers the magic link login instructions to the given user.
  """
  def deliver_login_instructions(%User{} = user, magic_link_url_fun)
      when is_function(magic_link_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "login")
    Repo.insert!(user_token)
    UserNotifier.deliver_login_instructions(user, magic_link_url_fun.(encoded_token))
  end

  @doc """
  Deletes the signed token with the given context.
  """
  def delete_user_session_token(token) do
    Repo.delete_all(from(UserToken, where: [token: ^token, context: "session"]))
    :ok
  end

  ## Token helper

  defp update_user_and_delete_all_tokens(changeset) do
    Repo.transact(fn ->
      with {:ok, user} <- Repo.update(changeset) do
        tokens_to_expire = Repo.all_by(UserToken, user_id: user.id)

        Repo.delete_all(from(t in UserToken, where: t.id in ^Enum.map(tokens_to_expire, & &1.id)))

        {:ok, {user, tokens_to_expire}}
      end
    end)
  end

  # ===================================================================
  # API SESSIONS — opaque revocable bearer tokens for the Flutter clients.
  # ===================================================================

  @doc "Create a long-lived, revocable API session. Returns the encoded token handed to the client."
  def create_api_session(%User{} = user) do
    {encoded, user_token} = UserToken.build_api_session_token(user)
    Repo.insert!(user_token)
    encoded
  end

  # Sliding window: bump inserted_at at most weekly so active users never expire
  # while idle rows still die at the 180-day ceiling. One cheap update, no
  # client-side refresh protocol needed.
  @api_session_touch_after_days 7

  @doc "Verify an API session token. Returns {:ok, user_id} | :error. Slides the session forward on active use."
  def get_user_id_by_api_session(token) when is_binary(token) do
    with {:ok, query} <- UserToken.verify_api_session_token_query(token),
         {user_id, %UserToken{} = row} when is_integer(user_id) <- Repo.one(query) do
      age_days = DateTime.diff(DateTime.utc_now(:second), row.inserted_at, :day)

      if age_days >= @api_session_touch_after_days do
        from(t in UserToken, where: t.id == ^row.id)
        |> Repo.update_all(set: [inserted_at: DateTime.utc_now(:second)])
      end

      {:ok, user_id}
    else
      _ -> :error
    end
  rescue
    # Auth verification must never 500 a socket connect; treat DB hiccups as a
    # failed credential (client retries).
    _ -> :error
  end

  def get_user_id_by_api_session(_), do: :error

  # Agent consent borrows the app's revocable login without copying its bearer
  # into the browser cookie or minting a second independent Mimi session.
  def agent_consent_session_ref(token) do
    with {:ok, query} <- UserToken.verify_api_session_token_query(token),
         {_, %UserToken{id: id}} <- Repo.one(query) do
      {:ok, id}
    else
      _ -> :error
    end
  end

  def agent_consent_user(ref) do
    days = UserToken.api_session_validity_in_days()
    Repo.one(from t in UserToken,
      join: u in assoc(t, :user),
      where: t.id == ^ref and t.context == "api_session" and t.inserted_at > ago(^days, "day"),
      select: u)
  end

  @doc "Revoke one API session (logout). Idempotent."
  def delete_api_session(token) when is_binary(token) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded} ->
        hashed = :crypto.hash(:sha256, decoded)
        Repo.delete_all(from(t in UserToken, where: t.token == ^hashed and t.context == "api_session"))
        :ok

      :error ->
        :ok
    end
  end

  def delete_api_session(_), do: :ok

  # ===================================================================
  # HANDOFF CODES — web verification -> client session, without a long-lived
  # credential ever riding a URL. 60s TTL, single use (row deleted on exchange).
  # ===================================================================

  def create_handoff(%User{} = user) do
    {encoded, user_token} = UserToken.build_handoff_token(user)
    Repo.insert!(user_token)
    encoded
  end

  def exchange_handoff(code) when is_binary(code) do
    with {:ok, query} <- UserToken.verify_handoff_token_query(code),
         {%User{} = user, %UserToken{} = row} <- Repo.one(query) do
      # Single use: delete-first, and only honor the exchange if WE deleted it —
      # two racing exchanges can both read the row, only one wins the delete.
      case Repo.delete_all(from(t in UserToken, where: t.id == ^row.id)) do
        {1, _} -> {:ok, user}
        _ -> :error
      end
    else
      _ -> :error
    end
  end

  def exchange_handoff(_), do: :error

  # ===================================================================
  # AUTH ATTEMPTS — magic link + 6-digit code, with explicit outcomes.
  # ===================================================================

  alias Autogenesis.Accounts.AuthAttempt

  @attempt_validity_minutes 15
  @code_length 6

  @doc """
  Start a login attempt: create the attempt row, mint the magic-link token AND a
  6-digit code (either completes the attempt), supersede older pending attempts,
  send the email, and record the provider message id when the adapter returns
  one.

  The code is the PRIMARY cross-context credential: it works no matter where the
  emailed link opens (scanner-eaten, wrong browser, other device), which is what
  makes the journey reliable. Returns {:ok, %AuthAttempt{}}.
  """
  def start_login_attempt(%User{} = user, magic_link_url_fun, client_meta \\ %{})
      when is_function(magic_link_url_fun, 1) do
    # Older pending attempts become "superseded" for funnel truth, but their
    # links/codes stay honorable within the 15-minute TTL — "the latest email
    # wins, recent ones still work" is the least surprising semantics when mail
    # arrives out of order.
    from(a in AuthAttempt,
      where: a.user_id == ^user.id and a.link_outcome == "pending"
    )
    |> Repo.update_all(set: [link_outcome: "superseded"])

    code =
      :crypto.strong_rand_bytes(4)
      |> :binary.decode_unsigned()
      |> rem(1_000_000)
      |> Integer.to_string()
      |> String.pad_leading(@code_length, "0")

    {encoded_token, user_token} = UserToken.build_email_token(user, "login")
    Repo.insert!(user_token)

    {:ok, attempt} =
      %AuthAttempt{}
      |> AuthAttempt.changeset(
        Map.merge(client_meta, %{
          user_id: user.id,
          email: user.email,
          code_hash: hash_attempt_code(user.id, code),
          # The hash of THIS attempt's link token — what lets a link
          # verification complete the one attempt it belongs to, instead of
          # blanket-completing every open attempt for the user.
          link_token_hash: user_token.token
        })
      )
      |> Repo.insert()

    delivery =
      UserNotifier.deliver_login_instructions(user, magic_link_url_fun.(encoded_token), code)

    attempt =
      case delivery do
        {:ok, meta} ->
          message_id = extract_message_id(meta)

          {:ok, updated} =
            attempt
            |> AuthAttempt.changeset(%{email_status: "sent", provider_message_id: message_id})
            |> Repo.update()

          updated

        _ ->
          {:ok, updated} =
            attempt
            |> AuthAttempt.changeset(%{email_status: "queued", fail_reason: "send_failed"})
            |> Repo.update()

          updated
      end

    {:ok, attempt}
  end

  # ===================================================================
  # ADDING A SECOND ADDRESS TO AN ACCOUNT (audit review, Sep 19 2026)
  #
  # `user_emails` is the set invitation resolution reads (`user_by_any_email/1`),
  # and until now nothing could put a row in it: `add_verified_email/3` had no
  # caller in the app at all. The profile card verifies the account's OWN
  # registered address and stops there, so an invitation sent to any other
  # address somebody owns – the work one, the old one – stayed unclaimable for
  # good, and with it the co-host elevation that rides the same redemption.
  #
  # The proof is the one IDENTITY-PLAN §5 already names: a code the platform
  # mailed to that inbox. Nothing in this pair can sign anybody in — there is
  # no link and no session — so the worst a wrong address can do is receive one
  # ignorable email.
  # ===================================================================

  @doc """
  Send a 6-digit code to `email` so `user` can add it to their account.

  `{:ok, attempt_id}` | `{:error, :invalid | :already | :taken}`. Refuses an
  address another account holds BEFORE mailing anything: a code somebody can
  never redeem is a worse answer than a plain no.
  """
  def start_add_email(%User{} = user, email) do
    normalized = UserEmail.normalize(email)

    cond do
      is_nil(normalized) or normalized == "" or not String.contains?(normalized, "@") ->
        {:error, :invalid}

      normalized in verified_emails(user) ->
        {:error, :already}

      match?(%User{}, user_by_any_email(normalized)) ->
        {:error, :taken}

      true ->
        code =
          :crypto.strong_rand_bytes(4)
          |> :binary.decode_unsigned()
          |> rem(1_000_000)
          |> Integer.to_string()
          |> String.pad_leading(@code_length, "0")

        {:ok, attempt} =
          %AuthAttempt{}
          |> AuthAttempt.changeset(%{
            user_id: user.id,
            email: normalized,
            code_hash: hash_attempt_code(user.id, code),
            # No link token: this attempt opens no session, so there is
            # nothing for a link to complete.
            link_outcome: "pending"
          })
          |> Repo.insert()

        UserNotifier.deliver_add_email_code(normalized, code, User.signature_name(user))
        {:ok, attempt.id}
    end
  end

  def start_add_email(_user, _email), do: {:error, :invalid}

  @doc """
  Finish it: the code as it arrived in that inbox. On success the address joins
  the account's verified set and the attempt is spent.

  `{:ok, email}` | `{:error, :invalid | :expired | :consumed | :too_many_attempts
  | :not_found | :taken}`. The attempt must belong to the caller — an id alone
  is never authority.
  """
  def confirm_add_email(%User{} = user, attempt_id, code) when is_binary(code) do
    with {:uuid, {:ok, _}} <- {:uuid, Ecto.UUID.cast(to_string(attempt_id))},
         %AuthAttempt{} = attempt <- Repo.get(AuthAttempt, to_string(attempt_id)),
         true <- attempt.user_id == user.id do
      cond do
        not is_nil(attempt.code_used_at) ->
          {:error, :consumed}

        DateTime.diff(DateTime.utc_now(:second), attempt.inserted_at, :minute) >= @attempt_validity_minutes ->
          {:error, :expired}

        attempt.code_attempts_left <= 0 ->
          {:error, :too_many_attempts}

        is_nil(attempt.code_hash) ->
          {:error, :invalid}

        not Plug.Crypto.secure_compare(attempt.code_hash, hash_attempt_code(user.id, String.trim(code))) ->
          attempt
          |> AuthAttempt.changeset(%{code_attempts_left: attempt.code_attempts_left - 1})
          |> Repo.update()

          {:error, :invalid}

        true ->
          case add_verified_email(user, attempt.email, "profile_confirm") do
            {:ok, _} ->
              complete_code_attempt(attempt)
              {:ok, attempt.email}

            {:error, :taken} ->
              {:error, :taken}

            _ ->
              {:error, :invalid}
          end
      end
    else
      _ -> {:error, :not_found}
    end
  end

  def confirm_add_email(_user, _attempt_id, _code), do: {:error, :not_found}

  defp extract_message_id(%{id: id}) when is_binary(id), do: id
  defp extract_message_id(%{"id" => id}) when is_binary(id), do: id
  defp extract_message_id(_), do: nil

  # Codes are 6 digits (10^6 space): hashed with the user id as pepper and
  # guarded by a 5-try budget + SpamGuard at the controller. Constant-time
  # compare so timing can't shave the space.
  defp hash_attempt_code(user_id, code),
    do: :crypto.hash(:sha256, "#{user_id}:#{code}")

  @doc """
  Verify a 6-digit code against an attempt. On success: confirms the user if
  needed, burns every outstanding login token + pending attempt for that user,
  and returns {:ok, user}. Failure reasons are a closed vocabulary — nothing
  here ever raises on hostile input.
  """
  def verify_attempt_code(attempt_id, code, opts \\ [])

  def verify_attempt_code(attempt_id, code, opts)
      when is_binary(attempt_id) and is_binary(code) do
    code = String.trim(code)

    with {:uuid, {:ok, _}} <- {:uuid, Ecto.UUID.cast(attempt_id)},
         %AuthAttempt{} = attempt <- Repo.get(AuthAttempt, attempt_id) do
      cond do
        # Single-use is PER CREDENTIAL, not per attempt. A link verified in
        # some browser (verified_web/verified_native) must NOT invalidate the
        # emailed code — the code is the advertised recovery for exactly the
        # "finished in Chrome, still stranded out of the app" journey. Only a
        # code that was itself already spent refuses.
        not is_nil(attempt.code_used_at) ->
          {:error, :consumed}

        attempt.link_outcome in ["expired", "failed", "rate_limited"] ->
          {:error, :expired}

        DateTime.diff(DateTime.utc_now(:second), attempt.inserted_at, :minute) >=
            @attempt_validity_minutes ->
          # Only rewrite outcomes that are still open — a verified_web row
          # stays truthful about its link even when its code aged out.
          if attempt.link_outcome in ["pending", "superseded"] do
            mark_attempt(attempt, "expired", "code_after_expiry")
          end

          {:error, :expired}

        attempt.code_attempts_left <= 0 ->
          {:error, :too_many_attempts}

        is_nil(attempt.code_hash) or is_nil(attempt.user_id) ->
          {:error, :invalid}

        not Plug.Crypto.secure_compare(
          attempt.code_hash,
          hash_attempt_code(attempt.user_id, code)
        ) ->
          attempt
          |> AuthAttempt.changeset(%{code_attempts_left: attempt.code_attempts_left - 1})
          |> Repo.update()

          {:error, :invalid_code}

        true ->
          case Repo.get(User, attempt.user_id) do
            nil ->
              {:error, :invalid}

            %User{} = user ->
              {:ok, user} = confirm_if_needed(user, opts)
              complete_code_attempt(attempt)
              burn_login_tokens(user.id)
              {:ok, user}
          end
      end
    else
      _ -> {:error, :not_found}
    end
  end

  def verify_attempt_code(_, _, _), do: {:error, :not_found}

  # Close the ONE attempt whose code was used. If its link already produced a
  # truthful outcome (verified_web/verified_native), keep it — code_used_at
  # carries the code's own story. Other open attempts stay open; the pruner
  # gives abandoned ones a terminal state.
  defp complete_code_attempt(%AuthAttempt{} = attempt) do
    now = DateTime.utc_now(:second)

    outcome =
      if attempt.link_outcome in ["pending", "superseded"],
        do: "code_verified",
        else: attempt.link_outcome

    attempt
    |> AuthAttempt.changeset(%{
      link_outcome: outcome,
      code_used_at: now,
      completed_at: now
    })
    |> Repo.update()
  end

  defp confirm_if_needed(%User{confirmed_at: nil} = user, opts) do
    case Repo.update(User.confirm_changeset(user)) do
      {:ok, user} -> {:ok, secure_contested_account(user, opts)}
      {:error, _} -> {:ok, user}
    end
  end

  defp confirm_if_needed(user, _opts), do: {:ok, user}

  # ===================================================================
  # CONTESTED-ACCOUNT DEFENSE (email squatting / account pre-hijack).
  #
  # Password registration issues a session before email ownership is proven,
  # so an unconfirmed account with a password may belong to someone who does
  # NOT control the inbox. The moment the inbox owner proves ownership (first
  # confirmation via link or code) WITHOUT presenting a session for that same
  # account, email ownership wins: the pre-confirmation password dies and so
  # does every pre-confirmation session. Revoking sessions alone is theater
  # while the squatter still knows the password — both go together.
  #
  # `self_user_id` (the bearer identity on the verify request) is what keeps
  # the fixed settings-flow regression fixed: a signed-in registrant
  # confirming their OWN email keeps their password and their sessions.
  # ===================================================================
  defp secure_contested_account(%User{} = user, opts) do
    self? = Keyword.get(opts, :self_user_id) == user.id

    if not self? and is_binary(user.hashed_password) do
      {:ok, cleared} =
        user
        |> Ecto.Changeset.change(hashed_password: nil)
        |> Repo.update()

      Repo.delete_all(
        from(t in UserToken,
          where: t.user_id == ^user.id and t.context in ["api_session", "session"]
        )
      )

      cleared
    else
      user
    end
  end

  defp burn_login_tokens(user_id) when is_integer(user_id) do
    Repo.delete_all(
      from(t in UserToken, where: t.user_id == ^user_id and t.context == "login")
    )

    :ok
  end

  defp burn_login_tokens(_), do: :ok

  defp mark_attempt(%AuthAttempt{} = attempt, outcome, reason) do
    attempt
    |> AuthAttempt.changeset(%{
      link_outcome: outcome,
      fail_reason: reason,
      completed_at: DateTime.utc_now(:second)
    })
    |> Repo.update()
  end

  @doc """
  Close the ONE attempt whose magic link was presented, with a truthful
  outcome. Replaces the old blanket-complete (which marked three requested
  emails as three successes when only one link was used). The login-token
  family burn lives in `login_user_by_magic_link`; other open attempts keep
  their honorable codes until the pruner expires them.

  Attempts minted before the `link_token_hash` migration match nothing here;
  they simply age out via `expire_stale_auth_attempts/0`.
  """
  def complete_login_attempt_by_link(token, outcome) when is_binary(token) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded} ->
        hashed = :crypto.hash(:sha256, decoded)
        now = DateTime.utc_now(:second)

        from(a in AuthAttempt,
          where:
            a.link_token_hash == ^hashed and
              a.link_outcome in ["pending", "superseded"]
        )
        |> Repo.update_all(set: [link_outcome: outcome, completed_at: now])

      :error ->
        :ok
    end

    :ok
  rescue
    _ -> :ok
  end

  def complete_login_attempt_by_link(_, _), do: :ok

  @doc """
  Give abandoned attempts a terminal outcome — "every attempt ends in a
  terminal state" is only true if someone closes the ones nobody finished.
  Runs from the DataPruner. Also sheds the (peppered, but only 10^6-space)
  code hashes the moment they stop being honorable.
  """
  def expire_stale_auth_attempts do
    now = DateTime.utc_now(:second)
    cutoff = DateTime.add(now, -(@attempt_validity_minutes + 5) * 60, :second)

    {expired, _} =
      from(a in AuthAttempt,
        where: a.link_outcome == "pending" and a.inserted_at < ^cutoff
      )
      |> Repo.update_all(
        set: [
          link_outcome: "expired",
          fail_reason: "abandoned",
          completed_at: now,
          code_hash: nil
        ]
      )

    # Superseded rows keep their (truthful) outcome; they just get closed and
    # shed their code hash once past TTL.
    {superseded, _} =
      from(a in AuthAttempt,
        where:
          a.link_outcome == "superseded" and is_nil(a.completed_at) and
            a.inserted_at < ^cutoff
      )
      |> Repo.update_all(set: [completed_at: now, code_hash: nil])

    # Link-verified attempts whose code was never entered keep a truthful
    # outcome but must still shed the (only 10^6-space) code hash once the
    # code stops being honorable.
    {hashes, _} =
      from(a in AuthAttempt,
        where: not is_nil(a.code_hash) and is_nil(a.code_used_at) and a.inserted_at < ^cutoff
      )
      |> Repo.update_all(set: [code_hash: nil])

    %{expired: expired, superseded_closed: superseded, hashes_shed: hashes}
  rescue
    _ -> %{}
  end

  @doc """
  Non-consuming status of a magic-link token, for the branded interstitial and
  status pages: :valid | :expired | :invalid. A GET must NEVER consume — mail
  scanners and previewers fetch links before humans do.
  """
  def magic_link_status(token) when is_binary(token) do
    case UserToken.magic_link_token_row_query(token) do
      {:ok, query, validity_minutes} ->
        case Repo.one(query) do
          nil ->
            :invalid

          %UserToken{inserted_at: inserted_at} ->
            age = DateTime.diff(DateTime.utc_now(:second), inserted_at, :minute)
            if age < validity_minutes, do: :valid, else: :expired
        end

      :error ->
        :invalid
    end
  rescue
    _ -> :invalid
  end

  def magic_link_status(_), do: :invalid

  @doc "Advance an attempt's email delivery status from a provider webhook. Matches by provider message id; unknown ids are ignored."
  def record_email_status(provider_message_id, status)
      when is_binary(provider_message_id) and is_binary(status) do
    from(a in AuthAttempt, where: a.provider_message_id == ^provider_message_id)
    |> Repo.update_all(set: [email_status: status])

    :ok
  rescue
    _ -> :ok
  end

  def record_email_status(_, _), do: :ok

  @doc """
  Prune stale users_tokens rows (called from the DataPruner worker).

  Aged rows LINGER on purpose for a while — an aged login row is what lets the
  status pages say "expired" instead of a generic "invalid" — but they must not
  linger forever. Windows are generous multiples of each context's validity:
  login (15 min valid) pruned after 1 day, handoff (60 s valid) after 1 hour,
  api_session (180 d valid, slides on use) after 200 days of inactivity,
  change-email (7 d valid) after 30 days. Session cookie tokens (14 d valid)
  after 30 days.
  """
  def prune_stale_tokens do
    now = DateTime.utc_now(:second)
    day = 86_400

    prune = fn context_match, seconds ->
      cutoff = DateTime.add(now, -seconds, :second)

      {count, _} =
        if String.ends_with?(context_match, "%") do
          Repo.delete_all(
            from(t in UserToken,
              where: like(t.context, ^context_match) and t.inserted_at < ^cutoff
            )
          )
        else
          Repo.delete_all(
            from(t in UserToken,
              where: t.context == ^context_match and t.inserted_at < ^cutoff
            )
          )
        end

      count
    end

    %{
      login: prune.("login", day),
      handoff: prune.("handoff", 3_600),
      api_session: prune.("api_session", 200 * day),
      session: prune.("session", 30 * day),
      change_email: prune.("change:%", 30 * day)
    }
  rescue
    _ -> %{}
  end
end
