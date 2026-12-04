defmodule Autogenesis.LastSeen do
  @moduledoc """
  WHEN DID THIS PERSON LAST OPEN THIS EVENT (UX-AUDIT-7 H2, H3).

  ## Why it exists

  The platform had exactly one reading of whether somebody has looked:
  `notification_deliveries.read_at`, which `Autogenesis.Reach` queries by
  `user_id`. Delivery rows exist for accounts and nothing else, so every
  question of the form "has this person seen it" was unanswerable for a link
  guest — and two separate things were quietly built on that silence:

    * "Who hasn't seen the change" dropped every link guest before it asked
      (UX-AUDIT-7 H2). On an event shared by a link the list came back empty,
      the watcher stands down on empty, and a host who trusts the desk read
      the absence of a row as "nobody to chase".
    * A standing "every week" wrote a regular's Going at every rollover for
      ever (UX-AUDIT-7 H3). Nothing could notice a regular who drifted away,
      so they were counted, catered for and seated every round.

  Both asked for the same fact and nothing else. This is it, built once.

  ## ONE READER, AND IT IS NOT A HOST (owner, Sep 19 2026)

  The first of those two is GONE, with the desk row it fed. What a guest did
  with a message – opened it, ignored it, muted it – is a fact about their
  relationship with Mimi, and a host is a third party to it (SEND-PLAN §1).
  The rule is scoped, not absolute: what a guest ANSWERED still reaches the
  host, because an answer is something they gave them.

  So the only reader left is `StandingRsvps`' review, and note which direction
  it runs in: it decides whether the platform may keep WRITING a Going on
  somebody's behalf. That is the platform declining to assert a fact it cannot
  stand behind – the opposite of reporting one. Reading a guest to say LESS
  about them is the legitimate use of this table, and the only one.

  Anything that wants to read it to tell a host something is wrong, and this
  is the paragraph it is wrong against.

  The one other reader (Sep 29 2026) tells the GUEST THEMSELVES: "4 new
  messages in the chat since you last looked", on an email the event sends
  them anyway (`ChatDelivery.unseen_counts/2`). Their own opens, told back to
  them only – nobody else ever reads it.

  ## The shape, and why

  ONE ROW PER (build, member_key), holding the LATEST open. `member_key` is the
  roster's unified id — an account id as a string, or a participant token — so
  one mechanism covers both kinds of person, which is the whole point.

  Not a log. The two questions are "has this person looked since we told them"
  and "has this person looked at all in the last four rounds", and the newest
  timestamp answers both. A log would grow with how often people look; this
  grows with the roster, which is the bound the rest of the event already has.

  ## The read that is NOT here

  `Reach`'s asymmetry governs every use: a recent open is a reason to STAND
  DOWN, never trustworthy enough to conclude from, and an old one is a reason
  to ASK — the host, on a desk row, or the guest, in one tap — never a reason
  to say that somebody does not know. Nothing in this module returns a verdict;
  it returns timestamps and the split `since/3` makes explicit, including the
  people we have no reading for at all.

  ## What counts as an open

  Joining the build channel (`BuildChannel.join/3`), which is every way into
  the event on every surface — the app, a share link, the rejoin link in every
  countdown email. A host's "As a guest" stand-in never stamps: it is nobody's
  open. Where check-in is on, an arrival stamps too (`CheckIns`), so a regular
  who turns up every week without ever opening the event is never read as
  absent.
  """

  import Ecto.Query

  alias Autogenesis.LastSeen.Seen
  alias Autogenesis.Repo

  @doc """
  Write down that this person has just opened this event.

  One single-row upsert against the unique index, no SELECT in front of it, and
  best-effort by construction: failing to write down an open must never cost
  somebody their join. Callers do not check the result.
  """
  def touch(build_id, member_key)
      when is_integer(build_id) and is_binary(member_key) and member_key != "" do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.insert_all(
      Seen,
      [%{build_id: build_id, member_key: String.slice(member_key, 0, 200), seen_at: now}],
      on_conflict: [set: [seen_at: now]],
      conflict_target: [:build_id, :member_key]
    )

    :ok
  rescue
    _ -> :ok
  end

  def touch(_, _), do: :ok

  @doc """
  The latest open for each of these people, as `%{member_key => DateTime}`.
  Keys with no reading at all are ABSENT from the map rather than nil — "we
  have never seen them look" and "they looked at the epoch" are different
  answers and the callers treat them differently.

  One query. An empty list of keys costs nothing.
  """
  def map(build_id, member_keys) when is_integer(build_id) and is_list(member_keys) do
    case Enum.filter(member_keys, &(is_binary(&1) and &1 != "")) do
      [] ->
        %{}

      keys ->
        from(s in Seen,
          where: s.build_id == ^build_id and s.member_key in ^keys,
          select: {s.member_key, s.seen_at}
        )
        |> Repo.all()
        |> Map.new()
    end
  rescue
    _ -> %{}
  end

  def map(_, _), do: %{}

  @doc """
  Everyone on this event we have ever seen look, as `%{member_key => DateTime}`.
  For the readers that want the whole roster at once (the Regulars line across
  rounds) rather than a named set.
  """
  def all(build_id) when is_integer(build_id) do
    from(s in Seen, where: s.build_id == ^build_id, select: {s.member_key, s.seen_at})
    |> Repo.all()
    |> Map.new()
  rescue
    _ -> %{}
  end

  def all(_), do: %{}

  @doc """
  Split these people three ways against a moment: who has opened the event
  since, who has not, and who we have NO reading for.

  The third list is the honest one and it is why this returns three and not
  two. Somebody with no row has never opened this event on any device — which
  is usually a host-added guest, or a roster that predates this table — and
  reading that as "hasn't seen it" would put a name in front of the host that
  nothing stands behind. Callers say so instead of guessing.

      %{seen: [key], unseen: [key], unknown: [key]}
  """
  def since(build_id, member_keys, %DateTime{} = moment)
      when is_integer(build_id) and is_list(member_keys) do
    stamps = map(build_id, member_keys)

    member_keys
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.uniq()
    |> Enum.reduce(%{seen: [], unseen: [], unknown: []}, fn key, acc ->
      bucket =
        case Map.get(stamps, key) do
          nil -> :unknown
          at -> if DateTime.compare(at, moment) != :lt, do: :seen, else: :unseen
        end

      Map.update!(acc, bucket, &[key | &1])
    end)
    |> Map.new(fn {k, v} -> {k, Enum.reverse(v)} end)
  end

  def since(_, _, _), do: %{seen: [], unseen: [], unknown: []}
end
