defmodule Autogenesis.MemoryLikes do
  @moduledoc """
  LIKES ON WHAT AN EVENT LEFT BEHIND — MEMORIES-PLAN §2.

  The first properly social primitive in the after phase, and the ranking
  signal the memories cover needs (§4's second link).

  ## Why the platform owns it

  A like taken on the memory view is a platform interaction on a platform
  surface. The `memories` pointer is a READ-THROUGH — the page keeps drawing
  its own gallery and the platform never writes into its rows — so the like
  lives in a side table keyed `(build_id, media_ref, member_key)`, exactly the
  way the RSVP decorates a roster it does not own.

  NOT A COUNTER. `array_increment_field` addresses a write by WHAT rather than
  by WHO (DOCTRINE-AUDIT §9c), which is how game-night's bar read two when one
  person tapped twice. Keyed by who, the second tap is a withdrawal.

  ## What the key depends on

  `media_ref` is the page's own row id. That is only safe because §1 settled
  that a memories source is DURABLE and never epochal — `EpochValidator`
  refuses a source that appears in both blocks — so rollover cannot clear the
  rows out from under their likes. A row the platform cannot identify gets no
  like control at all: a key that will not survive the next edit is worse than
  no key.

  ## Names

  Everyone admitted to the memory sees who liked a photograph, which is a
  DELIBERATE departure from the needs/transport rule (counts to everyone,
  names to hosts) and must not be "fixed" into consistency with
  `GuestPrivacy.hide_*_people/1`. A dietary need is a private fact the platform
  collected; a like is a public act by design, and the audience is a closed
  roster of people who were in the room.

  ## Accounts only, for now and by surface rather than by rule

  §2 argued that a token guest should be able to like — a heart is one tap and
  it makes the ranking better by having more voters. The only surface that
  draws memory media is the memory view, which hangs off the USER channel and
  has no token guests on it; token guests have no rail and no grid at all. So
  nothing here refuses a participant token, and `member_key` is the wider
  shape: the day a link guest gets a surface, this module is already right.
  """

  import Ecto.Query

  alias Autogenesis.Repo
  alias Autogenesis.Sandbox.MemoryLike

  @doc """
  Record one person's like. Idempotent — a second call from the same person on
  the same picture changes nothing rather than failing, because the unique
  index is the truth and a double tap is a double tap.
  """
  def like(build_id, media_ref, member_key)
      when is_integer(build_id) and is_binary(media_ref) and is_binary(member_key) do
    %MemoryLike{}
    |> MemoryLike.changeset(%{
      build_id: build_id,
      media_ref: media_ref,
      member_key: member_key
    })
    |> Repo.insert(on_conflict: :nothing, conflict_target: [:build_id, :media_ref, :member_key])
    |> case do
      {:ok, _} -> :ok
      {:error, _} = err -> err
    end
  end

  def like(_, _, _), do: {:error, :invalid}

  @doc "Withdraw it. Silent when there was nothing there — the end state is the same."
  def unlike(build_id, media_ref, member_key)
      when is_integer(build_id) and is_binary(media_ref) and is_binary(member_key) do
    from(l in MemoryLike,
      where:
        l.build_id == ^build_id and l.media_ref == ^media_ref and l.member_key == ^member_key
    )
    |> Repo.delete_all()

    :ok
  end

  def unlike(_, _, _), do: {:error, :invalid}

  @doc """
  Every like on this event: `%{media_ref => count}`.

  ONE QUERY for the whole event rather than one per picture — the memory view
  asks for all of them at once and a wall of forty photographs must not be
  forty round trips into the database.
  """
  def counts(build_id) when is_integer(build_id) do
    from(l in MemoryLike,
      where: l.build_id == ^build_id,
      group_by: l.media_ref,
      select: {l.media_ref, count(l.id)}
    )
    |> Repo.all()
    |> Map.new()
  rescue
    _ -> %{}
  end

  def counts(_), do: %{}

  @doc "The refs this viewer has liked on this event, as a MapSet."
  def mine(build_id, member_key) when is_integer(build_id) and is_binary(member_key) do
    from(l in MemoryLike,
      where: l.build_id == ^build_id and l.member_key == ^member_key,
      select: l.media_ref
    )
    |> Repo.all()
    |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  def mine(_, _), do: MapSet.new()

  @doc """
  The most-liked picture among `refs`, or nil when nobody has liked anything.

  Two ways in, one implementation. `top(refs, counts)` is the pure half, for a
  caller that already holds the counts — the memory view does, so it pays for
  one query rather than two. `top(build_id, refs)` reads them first.

  `refs` arrives OLDEST FIRST and the tie breaks to the earliest, per
  MEMORIES-PLAN §4. That is not arbitrary: a cover that swaps every time two
  photographs trade places is a face that changes for no reason anybody can
  see, and the earliest is the one link that never moves.
  """
  def top(refs, %{} = counts) when is_list(refs) do
    refs
    |> Enum.filter(&is_binary/1)
    |> Enum.reduce(nil, fn ref, best ->
      n = Map.get(counts, ref, 0)

      cond do
        n <= 0 -> best
        is_nil(best) -> {ref, n}
        # Strictly greater, so the EARLIEST of a tie survives the fold.
        n > elem(best, 1) -> {ref, n}
        true -> best
      end
    end)
    |> case do
      {ref, _n} -> ref
      _ -> nil
    end
  end

  def top(build_id, refs) when is_integer(build_id) and is_list(refs) do
    top(refs, counts(build_id))
  end

  def top(_, _), do: nil

  @doc """
  Everything the memory view needs about one event's likes, in one read:
  `{counts, mine}`.
  """
  def read(build_id, member_key) when is_integer(build_id) do
    {counts(build_id), if(is_binary(member_key), do: mine(build_id, member_key), else: MapSet.new())}
  end

  def read(_, _), do: {%{}, MapSet.new()}

  @doc """
  `read/2` across several events at once, for the album: `{counts, mine}`
  where `counts` is `%{{build_id, media_ref} => n}` and `mine` a MapSet of
  `{build_id, media_ref}`. TWO QUERIES however many events the page spans —
  the album is one screen over every night somebody has, and a query per
  event is the fan-out it must not grow.
  """
  def read_many(build_ids, member_key) when is_list(build_ids) do
    ids = build_ids |> Enum.filter(&is_integer/1) |> Enum.uniq()

    if ids == [] do
      {%{}, MapSet.new()}
    else
      counts =
        from(l in MemoryLike,
          where: l.build_id in ^ids,
          group_by: [l.build_id, l.media_ref],
          select: {{l.build_id, l.media_ref}, count(l.id)}
        )
        |> Repo.all()
        |> Map.new()

      mine =
        if is_binary(member_key) do
          from(l in MemoryLike,
            where: l.build_id in ^ids and l.member_key == ^member_key,
            select: {l.build_id, l.media_ref}
          )
          |> Repo.all()
          |> MapSet.new()
        else
          MapSet.new()
        end

      {counts, mine}
    end
  rescue
    _ -> {%{}, MapSet.new()}
  end

  def read_many(_, _), do: {%{}, MapSet.new()}

  @doc """
  Forget every like on one picture. Called when a row is gone for good — not
  on an edit, and never on rollover, which cannot reach a memories source.
  """
  def forget(build_id, media_ref) when is_integer(build_id) and is_binary(media_ref) do
    from(l in MemoryLike, where: l.build_id == ^build_id and l.media_ref == ^media_ref)
    |> Repo.delete_all()

    :ok
  end

  def forget(_, _), do: :ok
end
