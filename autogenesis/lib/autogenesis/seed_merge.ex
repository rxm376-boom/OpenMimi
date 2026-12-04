defmodule Autogenesis.SeedMerge do
  @moduledoc """
  Three-way merge of an event's declared seed against its live state.

  THE PROBLEM (DATA-PLAN §1). `Builds.load_state` used to mount with
  `Map.merge(seed_state, stored)` — the seed underneath, the live state on
  top. With only TWO versions in hand that is the only safe rule, and it has
  a consequence nobody had named: the mount PERSISTS what it merged, so after
  the very first mount `stored` holds every key, and from then on a changed
  seed for an existing key can never land again. The first mount froze every
  seeded value for the life of the event. An evolve could redesign the whole
  page and could not add one course to the potluck.

  THE FIX is not a new store, it is a third version. `Builds.load_state`
  records the seed it applied (see `Autogenesis.SeedBaseline`), so the next
  mount holds BASE (what the declaration said last time), THEIRS (what it says
  now) and OURS (what the event has lived since). That is an ordinary
  three-way merge, and it answers every case by asking one question per key:
  did the DECLARATION change?

    * declaration unchanged -> OURS wins, exactly as before. This is the
      common path and it is a byte-for-byte no-op, which is why a list that
      only ever accumulates (declared `[]`, grown by guests) is untouched by
      construction: its declaration never changes.
    * declaration changed, value untouched -> adopt THEIRS. Nobody loses
      anything and the host's edit lands.
    * declaration changed, value diverged -> per-ROW and per-FIELD, so a fixed
      title lands on a row somebody already claimed while the claim survives.

  BACKWARD COMPATIBLE BY CONSTRUCTION: with no recorded baseline (every event
  that exists today, on its next mount) every key falls through to OURS —
  today's behaviour precisely — and the baseline is recorded on that mount, so
  the event gains the merge from its next edit onward without a migration.

  IT REFUSES TO GUESS. Row merging needs a stable identity, so it requires
  every row in all three lists to be a map carrying a binary "id"; anything
  else keeps OURS whole. (Verified against the corpus: all 68 seeded row-lists
  carry an "id" on every row, so this is the real shape, not an aspiration.)
  A shape change between scalar and list keeps OURS for the same reason.

  DATES. The baseline stores BOTH halves: "raw" is the declaration as written,
  which is what change detection compares, and "applied" is what was actually
  written into state after `SeedDates.expand`. Comparing raw against raw means
  an unchanged `$today+3d` does not read as an edit every single day, and
  comparing OURS against "applied" means "has anyone touched this?" is asked
  of the exact bytes the platform last wrote.
  """

  # ====================================================================
  # PUBLIC
  # ====================================================================

  @doc """
  Merge a mounted seed over live state.

    * `base`     — the recorded baseline (`%{"raw" => %{}, "applied" => %{}}`)
                   or nil when this event has never recorded one.
    * `new_raw`  — the declaration as written in the AST, macros unexpanded.
    * `new_applied` — the same declaration after `SeedDates.expand`, i.e. the
                   values that would be written.
    * `stored`   — the live persisted state.

  Returns the state to mount. Keys live in `stored` but absent from the
  declaration are PRESERVED (an evolve that stops displaying a key must not
  destroy it — the same rule the DATA CONTRACT states in the prompt).
  """
  def merge(base, new_raw, new_applied, stored)
      when is_map(new_raw) and is_map(new_applied) and is_map(stored) do
    base_raw = baseline_half(base, "raw")
    base_applied = baseline_half(base, "applied")

    # Start from the live state so untouched and undeclared keys survive, then
    # decide each declared key on its own.
    Enum.reduce(new_applied, stored, fn {key, theirs}, acc ->
      cond do
        # The key is new to this event: seed it, exactly as before.
        not Map.has_key?(stored, key) ->
          Map.put(acc, key, theirs)

        # No baseline for this key (a pre-baseline event, or a key that was
        # already live before the platform started recording): today's rule.
        not Map.has_key?(base_raw, key) ->
          acc

        # The declaration has not changed. OURS wins — the common path.
        Map.get(base_raw, key) == Map.get(new_raw, key) ->
          acc

        true ->
          Map.put(
            acc,
            key,
            merge_value(Map.get(base_applied, key), theirs, Map.get(stored, key))
          )
      end
    end)
  end

  def merge(_base, _new_raw, new_applied, stored)
      when is_map(new_applied) and is_map(stored),
      do: Map.merge(new_applied, stored)

  @doc """
  The value to record as a baseline for this mount: the declaration as written
  and as applied. Kept here so the recorder and the merger cannot disagree
  about the shape.
  """
  def baseline(new_raw, new_applied) when is_map(new_raw) and is_map(new_applied) do
    %{"raw" => new_raw, "applied" => new_applied}
  end

  # ====================================================================
  # ONE KEY
  # ====================================================================

  # Nobody has touched this value since the platform wrote it, so the
  # declaration is the only opinion in the room.
  defp merge_value(base, theirs, ours) when ours == base, do: theirs

  defp merge_value(base, theirs, ours) do
    if row_list?(base) and row_list?(theirs) and row_list?(ours) do
      merge_rows(base, theirs, ours)
    else
      # A scalar somebody edited, or a shape change between scalar and list.
      # There is no principled merge and the live value is somebody's data.
      ours
    end
  end

  # ====================================================================
  # ROWS
  # ====================================================================

  defp merge_rows(base, theirs, ours) do
    base_by = by_id(base)
    theirs_by = by_id(theirs)
    ours_ids = MapSet.new(ours, &row_id/1)

    kept =
      Enum.reduce(ours, [], fn row, acc ->
        id = row_id(row)
        base_row = Map.get(base_by, id)
        their_row = Map.get(theirs_by, id)

        cond do
          # Still declared. Merge the declaration's edits field by field.
          their_row != nil and base_row != nil ->
            [merge_row(base_row, their_row, row) | acc]

          # Declared now, and already present here (a row the platform seeded
          # before it recorded baselines, or a collision on a chosen id):
          # leave it alone rather than overwrite somebody's copy.
          their_row != nil ->
            [row | acc]

          # The declaration DROPPED it. Only honour that when nobody has
          # touched the row — a dropped row carrying a claim is somebody's
          # participation and outranks a tidy-up.
          base_row != nil ->
            if row == base_row, do: acc, else: [row | acc]

          # Never declared: created here, always kept.
          true ->
            [row | acc]
        end
      end)
      |> Enum.reverse()

    insert_new(kept, theirs, ours_ids)
  end

  # Rows the declaration has ADDED land next to the neighbour they were
  # declared after, so a new course appears where the host meant it to rather
  # than at the bottom of the list.
  defp insert_new(kept, theirs, ours_ids) do
    theirs
    |> Enum.with_index()
    |> Enum.reject(fn {row, _i} -> MapSet.member?(ours_ids, row_id(row)) end)
    |> Enum.reduce(kept, fn {row, index}, acc ->
      predecessors =
        theirs
        |> Enum.take(index)
        |> MapSet.new(&row_id/1)

      at =
        acc
        |> Enum.with_index()
        |> Enum.reduce(0, fn {existing, i}, best ->
          if MapSet.member?(predecessors, row_id(existing)), do: i + 1, else: best
        end)

      List.insert_at(acc, at, row)
    end)
  end

  # A row the declaration edited, against a row the event has lived in. A field
  # the event has not touched takes the declaration's word; a field somebody
  # changed keeps it. This is what lets a corrected title land on a row that is
  # already claimed.
  defp merge_row(base_row, their_row, our_row) do
    fields = Map.keys(base_row) ++ Map.keys(their_row) ++ Map.keys(our_row)

    fields
    |> Enum.uniq()
    |> Enum.reduce(%{}, fn field, acc ->
      in_ours? = Map.has_key?(our_row, field)
      in_theirs? = Map.has_key?(their_row, field)
      untouched? = in_ours? and Map.get(our_row, field) == Map.get(base_row, field)

      cond do
        # The declaration renamed the field away and nobody had changed it.
        untouched? and not in_theirs? -> acc
        untouched? -> Map.put(acc, field, Map.get(their_row, field))
        in_ours? -> Map.put(acc, field, Map.get(our_row, field))
        in_theirs? -> Map.put(acc, field, Map.get(their_row, field))
        true -> acc
      end
    end)
  end

  # ====================================================================
  # SHAPES
  # ====================================================================

  defp baseline_half(base, half) when is_map(base) do
    case Map.get(base, half) do
      m when is_map(m) -> m
      _ -> %{}
    end
  end

  defp baseline_half(_base, _half), do: %{}

  # Every row a map carrying a binary "id" — the identity the merge keys on.
  # An empty list qualifies: [] against a declared list is a real comparison.
  defp row_list?(list) when is_list(list) do
    Enum.all?(list, fn
      %{"id" => id} when is_binary(id) -> true
      _ -> false
    end)
  end

  defp row_list?(_), do: false

  defp row_id(%{"id" => id}), do: id
  defp row_id(_), do: nil

  defp by_id(rows), do: Map.new(rows, fn row -> {row_id(row), row} end)
end
