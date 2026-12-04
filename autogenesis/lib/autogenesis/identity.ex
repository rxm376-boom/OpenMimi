defmodule Autogenesis.Identity do
  @moduledoc """
  ONE PERSON, ONE IDENTITY — folding a guest token into the account that owns
  it. Decision history in IDENTITY-PLAN.md.

  A guest is a server-signed `"guest:<uuid>"` (user_socket.ex mints it,
  `Auth.sign_guest/1` signs it). It is a first-class identity: the roster,
  `$context.caller_id`, `own_only`, claims, votes, RSVPs and the chat all key
  on it. It is also the identity most people arrive with, because answering an
  RSVP needs a name and an email and never an account (build_channel's
  `email_required` clause). So the same human routinely holds two identities,
  and everything they did as a guest is invisible to the account they later
  make.

  ## Why this REWRITES rather than aliases

  A generated page compares stored strings against `$context.caller_id`
  directly — `"$item.claimed_by == $context.caller_id"` is the corpus's
  commonest row test, `mine` derivations filter on it, `own_guard` enforces on
  it, `row_scope` "author" redacts on it. None of those go through a function
  this module could put an indirection inside: they are comparisons inside an
  AST the platform did not write. A read-time alias cannot reach them, so the
  keys move, once, in a transaction.

  ## The rewrite rule: VALUE EQUALITY, never field-name inference

  Which field holds the identity is the page's choice (`claimed_by`, `run_by`,
  `taken_by`, `presenter_id`, `logged_by`, `claimed_by_id` are all in the
  corpus) and this platform refuses to infer that. It does not have to: a guest
  id is `"guest:" <> UUID`, so any JSON string EQUAL to it is that identity and
  nothing else is. Map KEYS are walked too, because several surfaces key BY
  member id (sticker keys, `member_roles`, per-person vote maps).

  ONE DIRECTION ONLY, for the same reason: an account id is a small integer,
  and walking JSON for the value `42` would be a catastrophe.

  Type follows what an account already writes, so a comparison that held before
  the merge holds after it — JSON values take the INTEGER user id (what
  `$context.caller_id` carries for an account), map keys and `rsvps.member_key`
  take its string form.

  ## Proof

  This module does not decide proof; its callers do. Two things are proof:
  POSSESSION of a valid signed token (`absorb_signed/2`, the common case), and
  an account's CONFIRMED address (`absorb_by_email/1`, owner Sep 19 2026:
  "email is an identity we can use to unify their account").

  A claim code is NOT proof of an inbox any more (UX-AUDIT-3 H1): it rides the
  button of an email, and emails get forwarded. It redeems only an invitation
  sent to an address the account already holds (`Participants.claim_for_user/3`).

  A participant's self-typed email alone is never proof either – it only
  matches once the account has confirmed owning that address, so typing a
  stranger's address into an RSVP hands them nothing they did not already own.
  """

  import Ecto.Query, warn: false

  require Logger

  alias Autogenesis.Repo
  alias Autogenesis.Sandbox
  alias Autogenesis.Sandbox.Build
  alias Autogenesis.Sandbox.CollectionRecord
  alias Autogenesis.Sandbox.DispatchEvent
  alias Autogenesis.Sandbox.Participant
  alias Autogenesis.Sandbox.Rsvp
  alias Autogenesis.Sandbox.Store
  alias Autogenesis.BuildMessages.Message

  @doc """
  Absorb the guest identity carried by a SIGNED token into `user_id`.

  This is the possession proof: the token is server-signed and lives in that
  device's own storage, so presenting a valid one IS being that guest. An
  expired or forged token is not an error worth explaining to a caller — it is
  simply not that person — so it returns `{:error, :not_verified}`.
  """
  def absorb_signed(user_id, signed_token) when is_integer(user_id) and is_binary(signed_token) do
    case Autogenesis.Auth.verify_guest(signed_token) do
      {:ok, guest_id} -> absorb(user_id, "guest:" <> guest_id)
      :error -> {:error, :not_verified}
    end
  end

  def absorb_signed(_user_id, _token), do: {:error, :not_verified}

  @doc """
  EMAIL IS THE IDENTITY THAT UNIFIES AN ACCOUNT (owner, Sep 19 2026;
  UX-AUDIT-3 M8).

  A parent answers "going" to five school events as a guest, typing the same
  email each time, from whichever browser the link opened in. At the sixth
  they sign up with that email – and only the events from THAT browser used to
  come with them (possession, `absorb_signed/2`). The other four sat on
  identities nobody held.

  An account's CONFIRMED addresses are proof it owns them, so every guest
  record under one of those addresses is theirs: a guest that acted is
  absorbed, an invitation nobody opened is bound – each through
  `Participants.claim_for_user/3`, the one redemption door, which also lands
  a co-host invitation (UX-AUDIT-3 M3). An account whose address is NOT
  confirmed (a password sign-up before its email link) folds nothing: that is
  exactly the stranger-typed-your-address case the self-typed participant
  email must never unlock.

  Idempotent (an absorbed row is skipped). Returns how many records moved.
  """
  def absorb_by_email(%{id: user_id, confirmed_at: %DateTime{}} = user) when is_integer(user_id) do
    emails = Autogenesis.Accounts.verified_emails(user)

    from(p in Participant,
      where: p.email in ^emails and is_nil(p.absorbed_at) and is_nil(p.user_id),
      select: {p.build_id, p.claim_code}
    )
    |> Repo.all()
    |> Enum.count(fn {build_id, code} ->
      is_binary(code) and match?({:ok, _}, Autogenesis.Participants.claim_for_user(build_id, code, user_id))
    end)
  rescue
    e ->
      Logger.warning("Identity.absorb_by_email failed for user #{inspect(Map.get(user, :id))}: #{Exception.message(e)}")
      0
  end

  def absorb_by_email(_), do: 0

  @doc """
  Fold `guest_id` into `user_id` across every build it appears on.

  THE CALLER OWNS THE PROOF. Reaching this function means possession or a
  redeemed claim code has already been established.

  Idempotent: an absorbed participant row is skipped, and the rewrite is
  value-equality on a token that no longer appears once it has run.
  """
  def absorb(user_id, "guest:" <> _rest = guest_id) when is_integer(user_id) do
    build_ids = builds_touched(guest_id)

    # How the guest stood on each event, read BEFORE the rewrite marks their
    # participant rows absorbed (see `place_on_list/3`).
    standing =
      Map.new(
        Repo.all(
          from p in Participant,
            where: p.token == ^guest_id and is_nil(p.absorbed_at),
            select: {p.build_id, p.source}
        )
      )

    result =
      Repo.transaction(fn ->
        Enum.reduce(build_ids, %{builds: 0, rows: 0}, fn build_id, acc ->
          moved = absorb_build(build_id, user_id, guest_id)
          %{builds: acc.builds + 1, rows: acc.rows + moved}
        end)
      end)

    case result do
      {:ok, tally} ->
        # OUTSIDE the transaction on purpose: joining broadcasts on two PubSub
        # topics, and a broadcast inside a transaction can reach a subscriber
        # that then reads a row the transaction has not committed.
        Enum.each(build_ids, &place_on_list(&1, user_id, Map.get(standing, &1)))
        # And the name they gave themselves, into an account with none.
        Autogenesis.Participants.adopt_self_name(user_id, guest_id, build_ids)
        {:ok, Map.put(tally, :guest_id, guest_id)}

      {:error, reason} ->
        Logger.warning("identity absorb failed for #{guest_id}: #{inspect(reason)}")
        {:error, :absorb_failed}
    end
  end

  def absorb(_user_id, _guest_id), do: {:error, :not_a_guest}

  @doc """
  Every build this guest identity appears on.

  Four sources, and between them the coverage is complete rather than
  best-effort. A build a guest can OPEN is either public / link — where every
  dispatch writes a `dispatch_events` row carrying the actor token — or private,
  which cannot be opened without an invited participant row. So a page write
  with no participant row and no dispatch row is a write on a build the guest
  could not have reached.
  """
  def builds_touched(guest_id) when is_binary(guest_id) do
    parts = Repo.all(from p in Participant, where: p.token == ^guest_id, select: p.build_id)
    rsvps = Repo.all(from r in Rsvp, where: r.member_key == ^guest_id, select: r.build_id)
    msgs = Repo.all(from m in Message, where: m.actor_token == ^guest_id, select: m.build_id)
    events = Repo.all(from d in DispatchEvent, where: d.actor_token == ^guest_id, select: d.build_id)

    (parts ++ rsvps ++ msgs ++ events) |> Enum.reject(&is_nil/1) |> Enum.uniq()
  end

  def builds_touched(_), do: []

  @doc """
  Fold a guest token into an account ON ONE EVENT (UX-AUDIT-3 H1, completed by
  the audit review of Sep 19 2026).

  WHAT A CLAIM CODE BUYS IS THE EVENT IT WAS MAILED ABOUT. A guest token is a
  DEVICE, not a person, and a household tablet carries one token across
  everybody's events: redeeming Ana's invitation used to fold the whole token
  (`absorb/2`), so Ben's answers, photos and messages on a different event
  became Ana's and his device lost them. Proof per event, access per event.

  The wider fold still exists and is still right where the proof is wider:
  possession of the signed token (`absorb_signed/2`, the same-device merge) and
  an account's confirmed address (`absorb_by_email/1`, which walks each event's
  own invitation and proves each one separately).
  """
  def absorb_one(user_id, "guest:" <> _rest = guest_id, build_id)
      when is_integer(user_id) and is_integer(build_id) do
    standing =
      Repo.one(
        from p in Participant,
          where: p.token == ^guest_id and p.build_id == ^build_id and is_nil(p.absorbed_at),
          select: p.source
      )

    case Repo.transaction(fn -> absorb_build(build_id, user_id, guest_id) end) do
      {:ok, moved} ->
        # Outside the transaction, for the reason `absorb/2` gives.
        place_on_list(build_id, user_id, standing)
        Autogenesis.Participants.adopt_self_name(user_id, guest_id, [build_id])
        {:ok, %{builds: 1, rows: moved, guest_id: guest_id}}

      {:error, reason} ->
        Logger.warning("identity absorb_one failed for #{guest_id} on build #{build_id}: #{inspect(reason)}")
        {:error, :failed}
    end
  end

  def absorb_one(_user_id, _guest_id, _build_id), do: {:error, :not_verified}

  @doc """
  A GUEST MOVED DEVICE ON ONE EVENT (walk Oct 10 2026, F18). The emailed code
  or link repoints the participant to the new device's token and carries the
  RSVP (`Rsvps.migrate_key/3`), but everything else the old token wrote on
  this event stayed behind: the order the receipt was about drew under "Your
  tickets" only on the device that placed it. The page state (every surface)
  and the event's collection rows swap the old token for the new one – the
  same walk `absorb_build/3` makes for an account, token to token, on this
  event only. Returns how many stores and rows moved.

  Guest token to guest token only, for the moduledoc's reason: a `"guest:"`
  UUID equals nothing but itself. A still-pending invitation has written
  nothing to carry.
  """
  def carry_device(build_id, "guest:" <> _ = old_token, "guest:" <> _ = new_token)
      when is_integer(build_id) and old_token != new_token do
    states =
      from(s in Store, where: s.build_id == ^build_id and (s.key == "app_state" or like(s.key, "app_state:%")), select: s.key)
      |> Repo.all()
      |> Enum.count(fn key ->
        surface = if key == "app_state", do: "internal", else: String.replace_prefix(key, "app_state:", "")

        result =
          Autogenesis.Builds.StateServer.update_on(build_id, surface, fn stored ->
            moved = swap(stored, old_token, new_token)
            {moved, if(moved == stored, do: nil, else: moved)}
          end)

        case result do
          {:ok, %{} = moved} ->
            Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build_id}", {:app_state_changed, surface, moved})
            true

          _ ->
            false
        end
      end)

    rows =
      from(c in CollectionRecord, where: c.build_id == ^build_id)
      |> Repo.all()
      |> Enum.count(fn rec ->
        data = swap(rec.data, old_token, new_token)
        data != rec.data and match?({:ok, _}, rec |> Ecto.Changeset.change(%{data: data}) |> Repo.update())
      end)

    states + rows
  rescue
    e ->
      Logger.warning("identity carry_device failed on build #{build_id}: #{Exception.message(e)}")
      0
  end

  def carry_device(_build_id, _old_token, _new_token), do: 0

  # ---- one build ----

  defp absorb_build(build_id, user_id, guest_id) do
    key = Integer.to_string(user_id)

    moved =
      absorb_rsvps(build_id, user_id, guest_id, key) +
        # F57 (Journey 58): the arrival is the person's, like the answer.
        Autogenesis.CheckIns.migrate_key(build_id, guest_id, key) +
        absorb_collection_records(build_id, user_id, guest_id) +
        absorb_stores(build_id, user_id, guest_id) +
        absorb_messages(build_id, user_id, guest_id) +
        absorb_dispatch_events(build_id, user_id, guest_id) +
        absorb_reports(build_id, user_id, guest_id)

    absorb_ban(build_id, user_id, guest_id)
    mark_participant(build_id, user_id, guest_id)
    moved
  end

  # A guest's chat reports are also what hides those messages FOR THEM, so they
  # follow the person into the account — or the messages they reported would
  # reappear the moment they signed up. A message the account had already
  # reported keeps the account's row (the unique index allows one per reporter).
  defp absorb_reports(build_id, user_id, guest_id) do
    Repo.query!(
      """
      DELETE FROM content_reports g
      WHERE g.build_id = $1 AND g.reporter_token = $2 AND g.message_id IS NOT NULL
        AND EXISTS (SELECT 1 FROM content_reports a
                    WHERE a.kind = g.kind AND a.message_id = g.message_id AND a.reporter_id = $3)
      """,
      [build_id, guest_id, user_id]
    )

    %{num_rows: n} =
      Repo.query!(
        "UPDATE content_reports SET reporter_id = $3, reporter_token = NULL WHERE build_id = $1 AND reporter_token = $2",
        [build_id, guest_id, user_id]
      )

    n
  end

  # A ban on the guest's device is a ban on the person: signing up must not be
  # the way back in. The account inherits it unless it is already banned here.
  defp absorb_ban(build_id, user_id, guest_id) do
    Repo.query!(
      """
      UPDATE event_bans SET user_id = $3
      WHERE build_id = $1 AND guest_token = $2 AND user_id IS NULL
        AND NOT EXISTS (SELECT 1 FROM event_bans b WHERE b.build_id = $1 AND b.user_id = $3)
      """,
      [build_id, guest_id, user_id]
    )

    :ok
  end

  # An account's RSVP is keyed by the STRING form of its id (the column is a
  # string, and Rsvps.get/3 converts an integer caller to it), so that is what
  # the guest row becomes.
  defp absorb_rsvps(build_id, _user_id, guest_id, key) do
    rows = Repo.all(from r in Rsvp, where: r.build_id == ^build_id and r.member_key == ^guest_id)

    Enum.reduce(rows, 0, fn row, n ->
      existing =
        Repo.one(
          from r in Rsvp,
            where:
              r.build_id == ^build_id and r.member_key == ^key and
                r.item_key == ^(row.item_key || "")
        )

      cond do
        is_nil(existing) ->
          row
          |> Ecto.Changeset.change(%{member_key: key, set_by: rewrite_set_by(row.set_by, guest_id, key)})
          |> Repo.update!()

          n + 1

        # BOTH identities answered the same question. Keep whichever was said
        # LAST, because that is what the person most recently meant — and drop
        # the other rather than leaving two rows the unique index would refuse
        # anyway.
        DateTime.compare(row.updated_at, existing.updated_at) == :gt ->
          Repo.delete!(existing)

          row
          |> Ecto.Changeset.change(%{member_key: key, set_by: rewrite_set_by(row.set_by, guest_id, key)})
          |> Repo.update!()

          n + 1

        true ->
          Repo.delete!(row)
          n
      end
    end)
  end

  defp rewrite_set_by(set_by, guest_id, key) when set_by == guest_id, do: key
  defp rewrite_set_by(set_by, _guest_id, _key), do: set_by

  defp absorb_collection_records(build_id, user_id, guest_id) do
    from(c in CollectionRecord, where: c.build_id == ^build_id)
    |> Repo.all()
    |> Enum.reduce(0, fn rec, n ->
      data = swap(rec.data, guest_id, user_id)

      if data == rec.data do
        n
      else
        # The integer mirror column exists for indexed per-user queries and was
        # necessarily NULL while the author was a token. It can be filled now.
        created_by = if data["created_by"] == user_id, do: user_id, else: rec.created_by

        rec
        |> Ecto.Changeset.change(%{data: data, created_by: created_by})
        |> Repo.update!()

        n + 1
      end
    end)
  end

  # Page state, member_roles, the platform waitlist, every `epoch:*` snapshot —
  # all of it is one JSON blob per key on this build, so one walk covers every
  # surface a page invented for itself.
  defp absorb_stores(build_id, user_id, guest_id) do
    from(s in Store, where: s.build_id == ^build_id)
    |> Repo.all()
    |> Enum.reduce(0, fn row, n ->
      value = swap(row.value, guest_id, user_id)

      if value == row.value do
        n
      else
        row |> Ecto.Changeset.change(%{value: value}) |> Repo.update!()
        n + 1
      end
    end)
  end

  # The guest's typed name comes off with the token: the message is the
  # account's now, so the account's own name and avatar draw it.
  defp absorb_messages(build_id, user_id, guest_id) do
    {count, _} =
      from(m in Message, where: m.build_id == ^build_id and m.actor_token == ^guest_id)
      |> Repo.update_all(set: [user_id: user_id, actor_token: nil, actor_name: nil])

    count
  end

  defp absorb_dispatch_events(build_id, user_id, guest_id) do
    {count, _} =
      from(d in DispatchEvent, where: d.build_id == ^build_id and d.actor_token == ^guest_id)
      |> Repo.update_all(set: [user_id: user_id, actor_token: nil, actor_name: nil])

    count
  end

  # MARKED, never deleted (house rule): the row still carries the name, the
  # contact and the needs this person gave, and identity reads filter absorbed
  # rows out so the retired token stops resolving to a member.
  defp mark_participant(build_id, user_id, guest_id) do
    case Repo.get_by(Participant, build_id: build_id, token: guest_id) do
      nil ->
        :ok

      %Participant{absorbed_at: %DateTime{}} ->
        :ok

      %Participant{} = p ->
        p
        |> Ecto.Changeset.change(%{
          user_id: user_id,
          absorbed_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })
        |> Repo.update!()

        :ok
    end
  end

  # HISTORY MOVES; A PLACE ON THE LIST IS EARNED BY TODAY'S RULES (Sep 17 2026).
  #
  # Signing in used to put the account on the list of EVERY event the device's
  # token had ever touched — including one that had since gone invite-only, so
  # a guest who once voted on a link could sign in and walk back in. The rows
  # above still become the account's everywhere (they are the person's own
  # history); the list place follows the join rules as they stand now:
  #
  #   * an INVITED or host-kept guest ("invite" / "approved") is a member —
  #     the invitation is theirs whichever device redeems it: source "claim";
  #   * anybody else took part by the link, and is placed with source "link"
  #     only while the link still opens the event (`add_member/3` refuses a
  #     "link" place on an invite-only rung).
  defp place_on_list(build_id, user_id, participant_source) do
    case Repo.get(Build, build_id) do
      %Build{} = build ->
        source = if participant_source in ["invite", "approved"], do: "claim", else: "link"
        Sandbox.add_member(build, user_id, source)

      _ ->
        :ok
    end
  rescue
    e ->
      Logger.warning("identity place_on_list failed on #{build_id}: #{inspect(e)}")
      :ok
  end

  # ---- the walker ----

  # Replace every occurrence of `guest_id` with `user_id` inside a decoded JSON
  # value. Public (@doc false) so a test can drive it without a database.
  #
  # VALUES take the integer id, because that is what `$context.caller_id`
  # carries for an account and what the page's own comparisons are written
  # against. KEYS take the string form, because a JSON key cannot be an
  # integer.
  #
  # A string that merely CONTAINS the token is left alone — the rule is
  # equality, so nothing composed out of an id (a row id, a message body
  # quoting it) is ever rewritten.
  @doc false
  def swap(value, guest_id, user_id)

  def swap(value, guest_id, user_id) when is_binary(value) do
    if value == guest_id, do: user_id, else: value
  end

  def swap(value, guest_id, user_id) when is_list(value) do
    Enum.map(value, &swap(&1, guest_id, user_id))
  end

  def swap(value, guest_id, user_id) when is_map(value) and not is_struct(value) do
    key = to_string(user_id)

    # A map KEYED BY MEMBER can hold both identities at once — somebody who
    # voted as a guest and again after signing in, a sticker wall with a mark
    # from each. Rewriting the guest key on top of the account's would drop one
    # of them, and WHICH one would depend on map iteration order. So when the
    # account already holds that key its own value stands and the guest entry
    # is dropped: deterministic, and it keeps the value belonging to the
    # identity that survives.
    Enum.reduce(value, %{}, fn {k, v}, acc ->
      moved = swap(v, guest_id, user_id)

      cond do
        k != guest_id -> Map.put(acc, k, moved)
        Map.has_key?(value, key) -> acc
        true -> Map.put(acc, key, moved)
      end
    end)
  end

  def swap(value, _guest_id, _user_id), do: value
end
