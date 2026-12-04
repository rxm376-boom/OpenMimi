defmodule Autogenesis.Social do
  @moduledoc """
  Social graph operations.

  Public API:
    - `send_friend_request/2` — A sends request to B
    - `respond_to_request/3`  — accept or decline a pending request
    - `cancel_request/2`      — A cancels their own pending request
    - `unfriend/2`            — remove an accepted friendship
    - `block_user/2`          — A blocks B (removes any prior relationship)
    - `unblock_user/2`        — A unblocks B
    - `list_friends/1`        — A's accepted friends
    - `list_pending_requests/1` — A's incoming pending requests
    - `list_sent_requests/1`  — A's outgoing pending requests
    - `search_users/2`        — search by email or username (excludes self,
                                excludes blocked, decorates with relationship)
    - `relationship_status/2` — get the current edge between two users
  """

  import Ecto.Query
  require Logger
  alias Autogenesis.{Repo, Accounts}
  alias Autogenesis.Accounts.User
  alias Autogenesis.Social.Friend

  # ====================================================================
  # SEND / RESPOND / CANCEL
  # ====================================================================

  @doc """
  Send a friend request from `from_user` to a target user (looked up by
  username or email).

  Refuses if:
    - target_identifier doesn't match any user
    - target IS the requester
    - a relationship already exists (any status — pending, accepted, or
      blocked in either direction)

  Returns {:ok, friend} on success.
  """
  def send_friend_request(%User{} = from_user, target_identifier)
      when is_binary(target_identifier) do
    send_friend_request_to(from_user, find_user(target_identifier))
  end

  @doc """
  The same request to an account already resolved (by id, from a search row
  or a "People you've met" suggestion). `nil` answers exactly like an
  identifier that matched nobody.
  """
  def send_friend_request_to(%User{} = from_user, target) do
    case target do
      nil ->
        {:error, not_found_message()}

      %User{id: id} when id == from_user.id ->
        {:error, "You can't befriend yourself"}

      %User{} = target ->
        case relationship_status(from_user.id, target.id) do
          {:none} ->
            do_create_friend_row(from_user.id, target.id, "pending")

          {:blocked, blocker_id} ->
            # If WE blocked them, we can't friend them until we unblock.
            # If they blocked us, surface a generic "user not found" to
            # protect the blocker — same as social platforms do.
            if blocker_id == from_user.id do
              {:error, "You have blocked this user. Unblock them first."}
            else
              {:error, not_found_message()}
            end

          {:pending, _, _} ->
            {:error, "A request is already pending with this user"}

          {:accepted, _} ->
            {:error, "You are already friends"}
        end
    end
  end

  @doc """
  THE ONE ANSWER for "that identifier reaches nobody you can add": no such
  account, an address the person keeps private, or somebody who blocked you.
  One string, one code at the channel, so the reply cannot be used to learn
  which of the three it was — or whether an address has an account at all.
  """
  def not_found_message, do: "No one on Mimi matches that – check the username or full email."

  defp do_create_friend_row(from_id, to_id, status) do
    %Friend{}
    |> Friend.changeset(%{
      from_user_id: from_id,
      to_user_id: to_id,
      status: status,
      accepted_at: if(status == "accepted", do: DateTime.utc_now(), else: nil)
    })
    |> Repo.insert()
    |> case do
      {:ok, friend} ->
        # Broadcast to the recipient so their UI can badge / refresh.
        if status == "pending" do
          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "user_friend_events_#{to_id}",
            {:friend_request_received, friend}
          )

          # REACH: the request reached an open socket and nothing else.
          reach_person(to_id, from_id, "wants to connect with you on Mimi")
        end

        {:ok, friend}

      {:error, cs} ->
        {:error, format_changeset(cs)}
    end
  end

  @doc """
  Accept or decline a pending friend request.

  `responder_user` must be the `to_user_id` of the request (i.e. the recipient).
  Returns {:ok, friend} on accept, {:ok, :declined} on decline.
  """
  def respond_to_request(%User{} = responder_user, friend_id, response)
      when response in ["accept", "decline"] do
    case Repo.get(Friend, friend_id) do
      nil ->
        {:error, "Request not found"}

      %Friend{status: "pending", to_user_id: to_id} = friend
      when to_id == responder_user.id ->
        case response do
          "accept" ->
            friend
            |> Friend.changeset(%{
              status: "accepted",
              accepted_at: DateTime.utc_now()
            })
            |> Repo.update()
            |> case do
              {:ok, accepted} ->
                # Notify the original sender that their request was accepted.
                Phoenix.PubSub.broadcast(
                  Autogenesis.PubSub,
                  "user_friend_events_#{accepted.from_user_id}",
                  {:friend_request_accepted, accepted}
                )

                reach_person(accepted.from_user_id, accepted.to_user_id, "accepted your request")
                # What you did, kept in your own Alerts (owner, Sep 29 2026).
                Autogenesis.Notifications.record_history(
                  responder_user.id,
                  "You're friends with #{sender_name(accepted.from_user_id)} now.",
                  %{"kind" => "friend", "user_id" => to_string(accepted.from_user_id)},
                  "friend_requests"
                )

                {:ok, accepted}

              {:error, cs} ->
                {:error, format_changeset(cs)}
            end

          "decline" ->
            case Repo.delete(friend) do
              {:ok, _} ->
                # Kept for the one who ignored it, never told to the sender.
                Autogenesis.Notifications.record_history(
                  responder_user.id,
                  "You ignored #{sender_name(friend.from_user_id)}'s friend request.",
                  %{"kind" => "friend", "user_id" => to_string(friend.from_user_id)},
                  "friend_requests"
                )

                {:ok, :declined}

              {:error, _} ->
                {:error, "Could not decline"}
            end
        end

      %Friend{to_user_id: to_id} when to_id != responder_user.id ->
        # Someone else's request — don't reveal that it exists.
        {:error, "Request not found"}

      _ ->
        {:error, "Request is no longer pending"}
    end
  end

  @doc """
  Cancel a friend request you sent. Only the sender can cancel.
  """
  def cancel_request(%User{} = sender, friend_id) do
    case Repo.get(Friend, friend_id) do
      nil ->
        {:error, "Request not found"}

      %Friend{status: "pending", from_user_id: from_id} = friend
      when from_id == sender.id ->
        case Repo.delete(friend) do
          {:ok, _} -> :ok
          {:error, _} -> {:error, "Could not cancel"}
        end

      _ ->
        {:error, "Request not found"}
    end
  end

  # ====================================================================
  # UNFRIEND / BLOCK / UNBLOCK
  # ====================================================================

  @doc """
  Remove an accepted friendship. Either party may unfriend.
  Returns :ok or {:error, reason}.
  """
  def unfriend(%User{} = user, friend_user_id) when is_integer(friend_user_id) do
    case find_relationship_row(user.id, friend_user_id) do
      %Friend{status: "accepted"} = friend ->
        case Repo.delete(friend) do
          {:ok, _} ->
            # Notify the other side so their friends list refreshes.
            other_id = if friend.from_user_id == user.id, do: friend.to_user_id, else: friend.from_user_id

            Phoenix.PubSub.broadcast(
              Autogenesis.PubSub,
              "user_friend_events_#{other_id}",
              {:friend_removed, friend}
            )

            :ok

          {:error, _} ->
            {:error, "Could not unfriend"}
        end

      _ ->
        {:error, "Not friends with this user"}
    end
  end

  @doc """
  Block a user. Replaces any existing row with a "blocked" row where
  from_user_id = blocker and to_user_id = blocked.

  Unlike friending, this is unilateral — the blocked user is not notified.
  """
  def block_user(%User{} = blocker, target_user_id) when is_integer(target_user_id) do
    cond do
      blocker.id == target_user_id ->
        {:error, "You can't block yourself"}

      true ->
        Repo.transaction(fn ->
          # Delete any existing row between these two users (in either direction).
          existing = find_relationship_row(blocker.id, target_user_id)

          if existing do
            Repo.delete!(existing)
          end

          # Insert the block row.
          %Friend{}
          |> Friend.changeset(%{
            from_user_id: blocker.id,
            to_user_id: target_user_id,
            status: "blocked"
          })
          |> Repo.insert()
          |> case do
            {:ok, blocked} -> blocked
            {:error, cs} -> Repo.rollback(format_changeset(cs))
          end
        end)
        |> case do
          {:ok, blocked} -> {:ok, blocked}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  @doc """
  Remove a block. Only the blocker can unblock.
  """
  def unblock_user(%User{} = blocker, target_user_id) when is_integer(target_user_id) do
    case Repo.get_by(Friend,
           from_user_id: blocker.id,
           to_user_id: target_user_id,
           status: "blocked"
         ) do
      nil ->
        {:error, "Not blocked"}

      block ->
        case Repo.delete(block) do
          {:ok, _} -> :ok
          {:error, _} -> {:error, "Could not unblock"}
        end
    end
  end

  # ====================================================================
  # READ QUERIES
  # ====================================================================

  @doc """
  List a user's accepted friends. Each result is a %User{} plus the
  accepted_at timestamp (under a virtual field via select_merge style).

  Returns: [%{user: %User{}, accepted_at: dt, friend_id: id}]
  """
  def list_friends(user_id) do
    from(f in Friend,
      where: f.status == "accepted",
      where: f.from_user_id == ^user_id or f.to_user_id == ^user_id,
      join: u in User,
      on:
        u.id ==
          fragment(
            "CASE WHEN ? = ? THEN ? ELSE ? END",
            f.from_user_id,
            ^user_id,
            f.to_user_id,
            f.from_user_id
          ),
      order_by: [desc: f.accepted_at],
      select: %{user: u, accepted_at: f.accepted_at, friend_id: f.id}
    )
    |> Repo.all()
  end

  @doc """
  True if the two users share an accepted (community) connection. Used to gate
  features like direct messages to people you're actually connected with.
  """
  def connected?(user_a, user_b) when is_integer(user_a) and is_integer(user_b) do
    lo = min(user_a, user_b)
    hi = max(user_a, user_b)

    from(f in Friend,
      where: f.status == "accepted",
      where: fragment("LEAST(?, ?)", f.from_user_id, f.to_user_id) == ^lo,
      where: fragment("GREATEST(?, ?)", f.from_user_id, f.to_user_id) == ^hi
    )
    |> Repo.exists?()
  end

  def connected?(_, _), do: false

  @doc """
  Pending requests where the given user is the RECIPIENT.
  Decorated with the sender's user record.
  """
  def list_pending_requests(user_id) do
    from(f in Friend,
      where: f.status == "pending" and f.to_user_id == ^user_id,
      join: u in User,
      on: u.id == f.from_user_id,
      order_by: [desc: f.inserted_at],
      select: %{user: u, friend_id: f.id, sent_at: f.inserted_at}
    )
    |> Repo.all()
  end

  @doc """
  Pending requests where the given user is the SENDER.
  Decorated with the recipient's user record.
  """
  def list_sent_requests(user_id) do
    from(f in Friend,
      where: f.status == "pending" and f.from_user_id == ^user_id,
      join: u in User,
      on: u.id == f.to_user_id,
      order_by: [desc: f.inserted_at],
      select: %{user: u, friend_id: f.id, sent_at: f.inserted_at}
    )
    |> Repo.all()
  end

  @doc """
  List users blocked by the given user.
  """
  def list_blocked(user_id) do
    from(f in Friend,
      where: f.status == "blocked" and f.from_user_id == ^user_id,
      join: u in User,
      on: u.id == f.to_user_id,
      order_by: [desc: f.inserted_at],
      select: %{user: u, friend_id: f.id, blocked_at: f.inserted_at}
    )
    |> Repo.all()
  end

  @doc """
  Find people by NAME or USERNAME, or by a FULL email address. Up to 20.

  PEOPLE SEARCH IS NOT AN ADDRESS BOOK (Sep 2026). It used to ILIKE `%q%`
  on `users.email`, so `@acme.com` listed an employer's staff and any
  fragment of an address confirmed the account behind it — and
  `hide_email_from_others` was never read. Now:

    * a query shaped like an email address matches ONE account, on the
      whole normalized address (`users.email` or a proven `user_emails`
      address), and never an account that keeps its address private. Partial
      addresses match nothing at all;
    * anything else is a substring of the username or the signature name,
      from 3 characters (two-character names still match exactly). LIKE
      metacharacters are escaped, so `%` is a percent sign and not "everyone".

  Excludes the searcher, anyone either side of a block, and the platform's
  own steward account. Each result carries the relationship so the row can
  draw its action.
  """
  def search_users(searcher_user_id, query) when is_binary(query) do
    q = query |> String.trim() |> String.slice(0, 120)

    users =
      cond do
        email_query?(q) -> email_match(searcher_user_id, q)
        true -> name_matches(searcher_user_id, String.replace_prefix(q, "@", ""))
      end

    Enum.map(users, fn u ->
      %{user: u, relationship: relationship_status(searcher_user_id, u.id)}
    end)
  end

  def search_users(_searcher_user_id, _query), do: []

  @doc "Is this query a whole email address (and so an exact-match lookup)?"
  def email_query?(q) when is_binary(q),
    do: String.match?(String.trim(q), ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/)

  def email_query?(_), do: false

  @search_min 3
  @search_limit 20

  defp name_matches(searcher_user_id, q) do
    lower = String.downcase(q)

    cond do
      String.length(q) >= @search_min ->
        like = "%" <> escape_like(lower) <> "%"

        searchable(searcher_user_id)
        |> name_filter(like)
        |> order_by([u], asc: u.username, asc: u.signature_name, asc: u.id)
        |> limit(@search_limit)
        |> Repo.all()

      String.length(q) == 2 ->
        searchable(searcher_user_id)
        |> where([u], fragment("lower(?)", u.signature_name) == ^lower)
        |> order_by([u], asc: u.id)
        |> limit(@search_limit)
        |> Repo.all()

      true ->
        []
    end
  end

  @doc false
  # THE SUBSTRING MATCH, AND THE INDEXES' EXPRESSIONS. `lower(username)` and
  # `lower(signature_name)` are exactly what the trigram GIN indexes of
  # migration 20260917210000 are built on — Postgres reaches an expression
  # index only through the identical expression, so `ILIKE` on the bare
  # column, or `lower()` moved to the other side, would read the whole table
  # again. `like` is already lowercased and escaped; Postgres' default LIKE
  # escape is the backslash `escape_like/1` writes. Public for
  # `people_search_index_test.exs`, which EXPLAINs this very filter.
  def name_filter(query, like) when is_binary(like) do
    where(
      query,
      [u],
      fragment("lower(?) LIKE ?", u.username, ^like) or
        fragment("lower(?) LIKE ?", u.signature_name, ^like)
    )
  end

  defp email_match(searcher_user_id, q) do
    case Accounts.user_by_any_email(q) do
      %User{id: id, hide_email_from_others: false} ->
        searchable(searcher_user_id) |> where([u], u.id == ^id) |> Repo.all()

      _ ->
        []
    end
  end

  # Everyone a search may return: not the searcher, nobody on either side of
  # a block, not the steward that holds a departed host's events.
  defp searchable(searcher_user_id) do
    blocked_by_them =
      from(f in Friend,
        where: f.status == "blocked" and f.to_user_id == ^searcher_user_id,
        select: f.from_user_id
      )

    blocked_by_me =
      from(f in Friend,
        where: f.status == "blocked" and f.from_user_id == ^searcher_user_id,
        select: f.to_user_id
      )

    from(u in User,
      where: u.id != ^searcher_user_id,
      where: u.id not in subquery(blocked_by_them),
      where: u.id not in subquery(blocked_by_me),
      where: u.email != ^Accounts.steward_email(),
      # TEAMS-PLAN §2: a team is a host, not a person to befriend.
      where: u.kind == "person"
    )
  end

  defp escape_like(s), do: String.replace(s, ~r/([\\%_])/, "\\\\\\1")

  @doc """
  Get the current relationship between two users.

  Returns one of:
    {:none}
    {:pending, friend_id, :you_sent | :they_sent}
    {:accepted, friend_id}
    {:blocked, blocker_user_id}  -- blocker_user_id tells the caller who blocked whom
  """
  def relationship_status(user_a_id, user_b_id) do
    case find_relationship_row(user_a_id, user_b_id) do
      nil ->
        {:none}

      %Friend{status: "pending", from_user_id: from_id, id: id} ->
        if from_id == user_a_id, do: {:pending, id, :you_sent}, else: {:pending, id, :they_sent}

      %Friend{status: "accepted", id: id} ->
        {:accepted, id}

      %Friend{status: "blocked", from_user_id: from_id} ->
        {:blocked, from_id}
    end
  end

  # ====================================================================
  # THE GRAPH AS QUERIES — friend ids, mutuals, and who you've met
  # ====================================================================

  @doc "Ids of the user's accepted friends (direction-free)."
  def friend_ids(user_id) when is_integer(user_id) do
    friend_ids_query(user_id) |> Repo.all()
  end

  def friend_ids(_), do: []

  @doc "An Ecto subquery-able query of the user's accepted friend ids."
  def friend_ids_query(user_id) do
    from(f in Friend,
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
  end

  @doc "Ids of users with a block in EITHER direction against this user."
  def blocked_either_way_ids(user_id) when is_integer(user_id) do
    from(f in Friend,
      where: f.status == "blocked",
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
    |> Repo.all()
  end

  @doc """
  EVENT CHAT HONOURS A BLOCK (Sep 16 2026). The block dialog promised "you
  won't see each other", and an event chat both people were in showed every
  message anyway. Is there a block in EITHER direction between two accounts?
  Guests and Mimi's own posts have no account, so they are never hidden.
  """
  def blocked_between?(a, b) when is_integer(a) and is_integer(b) and a != b do
    Repo.exists?(
      from(f in Friend,
        where: f.status == "blocked",
        where:
          (f.from_user_id == ^a and f.to_user_id == ^b) or
            (f.from_user_id == ^b and f.to_user_id == ^a)
      )
    )
  rescue
    _ -> false
  end

  def blocked_between?(_a, _b), do: false

  @doc """
  `messages` without the ones sent by an account blocked either way against
  `viewer_id`. Reads `user_id` off a message struct or a serialized payload
  (atom or string key). One query, and none when the viewer is not an account.
  """
  def without_blocked_senders(messages, viewer_id) when is_list(messages) and is_integer(viewer_id) do
    case blocked_either_way_ids(viewer_id) do
      [] ->
        messages

      ids ->
        hidden = MapSet.new(ids)
        Enum.reject(messages, &MapSet.member?(hidden, message_sender_id(&1)))
    end
  rescue
    _ -> messages
  end

  def without_blocked_senders(messages, _viewer_id), do: messages

  defp message_sender_id(%{user_id: id}), do: id
  defp message_sender_id(%{"user_id" => id}), do: id
  defp message_sender_id(_), do: nil

  @doc """
  Mutuals: friends of the user's friends who are NOT already the user's
  friends, not the user, and not blocked either way. `%{mutual_id => [via
  friend ids]}` so the caller can say "through Priya". Two queries.
  """
  def mutuals(user_id) when is_integer(user_id) do
    friends = friend_ids(user_id)

    if friends == [] do
      %{}
    else
      exclude = MapSet.new([user_id | friends] ++ blocked_either_way_ids(user_id))

      from(f in Friend,
        where: f.status == "accepted",
        where: f.from_user_id in ^friends or f.to_user_id in ^friends,
        select: {f.from_user_id, f.to_user_id}
      )
      |> Repo.all()
      |> Enum.reduce(%{}, fn {a, b}, acc ->
        acc
        |> maybe_via(a, b, friends, exclude)
        |> maybe_via(b, a, friends, exclude)
      end)
    end
  end

  def mutuals(_), do: %{}

  # a is a friend, b is the candidate mutual reached through a
  defp maybe_via(acc, a, b, friends, exclude) do
    if a in friends and not MapSet.member?(exclude, b) do
      Map.update(acc, b, [a], &Enum.uniq([a | &1]))
    else
      acc
    end
  end

  @doc """
  People you've met at events — the co-attendance graph as friend
  SUGGESTIONS (additive to requests, never a replacement): accounts that
  share a build with the user (owner or collaborator on either side),
  minus friends, pending requests and blocks. Ranked by how many events
  they share; carries one shared title for the "from Friendsgiving" line.
  """
  def suggested_people(user_id, limit \\ 12) when is_integer(user_id) do
    alias Autogenesis.Sandbox.{Build, Collaborator}

    my_builds =
      from(c in Collaborator, where: c.user_id == ^user_id, select: c.build_id)
      |> Repo.all()
      |> Kernel.++(from(b in Build, where: b.owner_id == ^user_id, select: b.id) |> Repo.all())
      |> Enum.uniq()

    if my_builds == [] do
      []
    else
      related =
        from(f in Friend,
          where: f.from_user_id == ^user_id or f.to_user_id == ^user_id,
          select: {f.from_user_id, f.to_user_id}
        )
        |> Repo.all()
        |> Enum.flat_map(fn {a, b} -> [a, b] end)
        |> MapSet.new()
        |> MapSet.put(user_id)

      people =
        from(c in Collaborator,
          where: c.build_id in ^my_builds and c.user_id != ^user_id,
          join: b in Build,
          on: b.id == c.build_id,
          select: {c.user_id, b.title}
        )
        |> Repo.all()
        |> Kernel.++(
          from(b in Build, where: b.id in ^my_builds and b.owner_id != ^user_id, select: {b.owner_id, b.title})
          |> Repo.all()
        )
        |> Enum.reject(fn {uid, _} -> MapSet.member?(related, uid) end)
        |> Enum.group_by(fn {uid, _} -> uid end, fn {_, title} -> title end)
        |> Enum.map(fn {uid, titles} -> {uid, Enum.uniq(titles)} end)
        |> Enum.sort_by(fn {_uid, titles} -> -length(titles) end)
        |> Enum.take(limit)

      ids = Enum.map(people, &elem(&1, 0))
      users = from(u in User, where: u.id in ^ids) |> Repo.all() |> Map.new(&{&1.id, &1})

      Enum.flat_map(people, fn {uid, titles} ->
        case Map.get(users, uid) do
          %User{} = u -> [%{user: u, shared_count: length(titles), shared_title: List.first(titles)}]
          _ -> []
        end
      end)
    end
  end

  def suggested_people(_, _), do: []

  # ====================================================================
  # INTERNAL HELPERS
  # ====================================================================

  # Find a relationship row regardless of which user is "from" or "to".
  defp find_relationship_row(user_a_id, user_b_id) do
    from(f in Friend,
      where:
        (f.from_user_id == ^user_a_id and f.to_user_id == ^user_b_id) or
          (f.from_user_id == ^user_b_id and f.to_user_id == ^user_a_id),
      limit: 1
    )
    |> Repo.one()
  end

  # Identifier resolution: username first (case-insensitive), then a WHOLE
  # email address — and an address only reaches an account that lets others
  # find it by address, the same rule search_users/2 applies. A private
  # address resolves to nil, which answers exactly like no account at all.
  defp find_user(identifier) do
    trimmed = String.trim(identifier)
    # Strip leading @ if present, since users may type @alice42
    cleaned = String.replace_prefix(trimmed, "@", "")

    by_username =
      case Accounts.get_user_by_username(cleaned) do
        # TEAMS-PLAN §2: a team shares the handle pool but is nobody's friend.
        %User{kind: "team"} -> nil
        %User{} = u -> if Accounts.steward?(u), do: nil, else: u
        nil -> nil
      end

    by_username ||
      if email_query?(trimmed) do
        case Accounts.user_by_any_email(trimmed) do
          %User{hide_email_from_others: false} = u -> if Accounts.steward?(u), do: nil, else: u
          _ -> nil
        end
      end
  end

  # REACH (Sep 2026): push, or email when there is no app — see
  # `Notifications.reach_out/2`. Background, so a request never waits on a
  # mailer.
  defp reach_person(to_id, actor_id, phrase) do
    Task.start(fn ->
      name =
        case Repo.get(User, actor_id) do
          %User{} = u -> User.signature_name(u)
          _ -> "Someone"
        end

      Autogenesis.Notifications.reach_out(to_id, %{
        # Its own category (PRODUCT-FLOW "Switches that do more than they say"):
        # under "social" the Friend requests switch was never read, and the
        # Visits & guestbook switch silenced requests instead.
        category: "friend_requests",
        title: "Mimi",
        body: "#{name} #{phrase}",
        subject: "#{name} #{phrase}",
        data: %{"kind" => "friend", "user_id" => to_string(actor_id)},
        throttle: {:friend_email, to_id, actor_id},
        from_user_id: actor_id
      })
    end)
  end

  defp sender_name(user_id) do
    case Repo.get(User, user_id) do
      %User{} = u -> User.signature_name(u)
      _ -> "Someone"
    end
  end

  defp format_changeset(cs) do
    cs.errors
    |> Enum.map(fn {field, {msg, _opts}} -> "#{field} #{msg}" end)
    |> Enum.join("; ")
  end
end
