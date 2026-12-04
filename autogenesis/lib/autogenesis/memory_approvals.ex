defmodule Autogenesis.MemoryApprovals do
  @moduledoc """
  PHOTO APPROVAL — the table, and nothing else.

  THE INVARIANT, stated once and depended on everywhere: while an event's gate
  is on, a photograph is visible to other guests IF AND ONLY IF it has a row
  here that says `approved`. Not a timestamp comparison, not "added after the
  switch was flipped". That is what keeps the projection rule a pure set
  membership test and what stops the desk count and the album from ever
  disagreeing about which pictures are waiting.

  ## Three states, one of them with no row (Sep 16 2026)

    * NO ROW — waiting for a host. The desk counts these.
    * `approved` — everybody sees it. `approved_refs/1` is exactly these.
    * `hidden` — a host said "Keep it hidden", took an approval back, or Mimi
      moderating kept it out. Only the HOSTS see it — since Sep 18 2026 not
      even whoever added it (owner: "as if it didn't exist"; they are told
      it wasn't shared instead). It has stopped WAITING: a decision was made,
      so the desk no longer asks for one.

  The owner's call, reversing MEMORIES-PLAN §10's "no rejected state". The
  reason that rejection gave — a third state has to be kept in step with the
  invariant — is answered by where the state lives: every reader already asks
  `approved_refs/1`, and a hidden photograph is simply not in it, the same as
  a pending one. Only the desk's count had to learn the difference.

  HIDING IS NOT DELETING. It never removes anybody's upload; "Take this photo
  down" is its own act, and deleting a photograph removes its row here
  (`forget/2`) so a restore does not come back already approved.

  WHOEVER ADDED IT ALWAYS SEES IT. A pending photograph is not withheld from
  the person who took it — it sits in their album exactly where they put it,
  and the only thing the gate changes is whether anybody ELSE receives the
  row. That is enforced in `StateProjection`, not here, because it is a
  property of the viewer rather than of the picture.

  ## Direction of dependency

  This module knows about the TABLE. It never reads the `memories` pointer and
  never decodes an AST, so `Autogenesis.Memories` can call it freely — the
  arrow points one way, and the album's own reads (`approved_items/1`,
  `pending_items/1`) live over there where the pointer already is.

  ## Turning the gate on

  Approving everything already in the album is the caller's job (the channel
  does it through `approve_many/3`), not a side effect hidden in here. Those
  pictures were already visible to everybody; hiding them retroactively is a
  change nobody asked for. Only what arrives afterwards waits.
  """

  import Ecto.Query
  require Logger

  alias Autogenesis.Repo
  alias Autogenesis.Sandbox.MemoryApproval

  @doc """
  Is this event gating its photographs? False for everything that never asked.

  Two ways in, one rule. The host's "check photos first", or MIMI CHECKING
  (`Autogenesis.Screening`, the `screening` column): while she checks, a new
  photograph is a waiting one until her verdict writes its row – so an
  unchecked picture never reaches anybody but whoever added it, and every
  reader below needed no second rule.
  """
  def gated?(%{photo_approval: true}), do: true
  def gated?(%{screening: true}), do: true
  def gated?(_build), do: false

  @doc """
  Every approved `media_ref` on this event, as a MapSet.

  A SET, and read ONCE where the scope config is assembled, because
  `StateProjection.project/3` is required to stay a pure, DB-free transform —
  the build channel caches the scope config for the life of the socket on
  exactly that promise.
  """
  def approved_refs(build_id) when is_integer(build_id) do
    MemoryApproval
    |> where([a], a.build_id == ^build_id and a.state == "approved")
    |> select([a], a.media_ref)
    |> Repo.all()
    |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  def approved_refs(%{id: id}) when is_integer(id), do: approved_refs(id)
  def approved_refs(_), do: MapSet.new()

  @doc """
  Both decided sets in ONE query: `{approved, hidden}`, each a MapSet.

  For the surfaces that have to tell a host's three states apart (the desk
  count, the markers, the drop) — reading `approved_refs/1` and then the
  hidden set separately would be two trips for one table.
  """
  def decisions(build_id) when is_integer(build_id) do
    MemoryApproval
    |> where([a], a.build_id == ^build_id)
    |> select([a], {a.media_ref, a.state})
    |> Repo.all()
    |> Enum.reduce({MapSet.new(), MapSet.new()}, fn
      {ref, "hidden"}, {approved, hidden} -> {approved, MapSet.put(hidden, ref)}
      {ref, _approved}, {approved, hidden} -> {MapSet.put(approved, ref), hidden}
    end)
  rescue
    _ -> {MapSet.new(), MapSet.new()}
  end

  def decisions(%{id: id}) when is_integer(id), do: decisions(id)
  def decisions(_), do: {MapSet.new(), MapSet.new()}

  @doc """
  Let one photograph through. Idempotent — approving twice is one approval,
  and the first approver stays recorded. Over a HIDDEN photograph it flips the
  row back to approved: "Show everyone" after "Keep it hidden".
  """
  def approve(build_id, media_ref, approved_by \\ nil)

  def approve(build_id, media_ref, approved_by)
      when is_integer(build_id) and is_binary(media_ref) and media_ref != "" do
    if String.length(media_ref) <= 200, do: approve_many(build_id, [media_ref], approved_by), else: :error
  end

  def approve(_build_id, _media_ref, _approved_by), do: :error

  @doc """
  Approve a list of refs at once — the batch that runs as the gate is switched
  on, and the one write `approve/3` goes through. Safe to re-run, which
  matters because the switch is a toggle somebody can flip twice: a row that
  is already approved is left exactly as it was (its approver and its time
  are the record), and only a HIDDEN row is flipped.

  Flipping hidden rows in the switch-on batch is deliberate. With the gate off
  every picture was visible to everybody a second ago, so a hide left over
  from an earlier gated stretch would otherwise re-hide something retroactively
  — the change §10 forbids.
  """
  def approve_many(build_id, media_refs, approved_by \\ nil)

  def approve_many(build_id, media_refs, approved_by)
      when is_integer(build_id) and is_list(media_refs) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    by = approved_by && to_string(approved_by)

    upsert(
      build_id,
      media_refs,
      %{state: "approved", approved_by: by, hidden_by: nil, hidden_at: nil, inserted_at: now, updated_at: now},
      from(a in MemoryApproval,
        where: a.state != "approved",
        update: [set: [state: "approved", approved_by: ^by, updated_at: ^now]]
      )
    )
  end

  def approve_many(_build_id, _refs, _by), do: :error

  @doc """
  KEEP ONE PHOTOGRAPH HIDDEN — a host declining a waiting picture, or taking
  an approval back. Either way the row says `hidden`: nobody but whoever added
  it (and the hosts) sees it, and it stops counting as waiting.

  NOT a delete. The upload stays exactly where its author put it. Idempotent,
  and the first hide stays recorded.
  """
  def hide(build_id, media_ref, hidden_by \\ nil)

  def hide(build_id, media_ref, hidden_by)
      when is_integer(build_id) and is_binary(media_ref) and media_ref != "" do
    if String.length(media_ref) <= 200 do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      by = hidden_by && to_string(hidden_by)

      upsert(
        build_id,
        [media_ref],
        %{state: "hidden", approved_by: nil, hidden_by: by, hidden_at: now, inserted_at: now, updated_at: now},
        from(a in MemoryApproval,
          where: a.state != "hidden",
          update: [set: [state: "hidden", hidden_by: ^by, hidden_at: ^now, updated_at: ^now]]
        )
      )
    else
      :error
    end
  end

  def hide(_build_id, _media_ref, _hidden_by), do: :error

  @doc "The state of one photograph: \"approved\", \"hidden\", or nil (waiting)."
  def state_of(build_id, media_ref) when is_integer(build_id) and is_binary(media_ref) do
    MemoryApproval
    |> where([a], a.build_id == ^build_id and a.media_ref == ^media_ref)
    |> select([a], a.state)
    |> Repo.one()
  rescue
    _ -> nil
  end

  def state_of(_, _), do: nil

  @doc """
  A photograph was DELETED: its decision goes with it.

  Without this the row outlived the picture, and the page's undo — which
  restores the same row id — brought the photograph back already approved,
  past a host who never saw it return. A restored photograph waits again.
  Keyed on the ids a delete actually dropped, so a refused `own_only` delete
  forgets nothing.
  """
  def forget(build_id, media_refs) when is_integer(build_id) and is_list(media_refs) do
    refs = media_refs |> Enum.map(&to_string/1) |> Enum.reject(&(&1 == "")) |> Enum.uniq()

    if refs != [] do
      MemoryApproval
      |> where([a], a.build_id == ^build_id and a.media_ref in ^refs)
      |> Repo.delete_all()
    end

    :ok
  rescue
    error ->
      Logger.warning("memory_approval forget failed: #{inspect(error)}")
      :error
  end

  def forget(_build_id, _refs), do: :ok

  # CHUNKED, because this is the one write in the product whose size is the
  # page's to decide: an album is as long as the guests made it, eight columns
  # a row against Postgres's parameter ceiling puts the limit near 8k, and the
  # statement that fails takes the whole batch — which under the invariant
  # hides every picture already on the wall.
  #
  # `on_conflict` is a QUERY with a WHERE, so a row already in the target
  # state is not touched at all: its who and when are the record.
  defp upsert(build_id, media_refs, fields, on_conflict) do
    rows =
      media_refs
      |> Enum.filter(&(is_binary(&1) and &1 != "" and String.length(&1) <= 200))
      |> Enum.uniq()
      |> Enum.map(&Map.merge(fields, %{build_id: build_id, media_ref: &1}))

    rows
    |> Enum.chunk_every(500)
    |> Enum.each(fn chunk ->
      Repo.insert_all(MemoryApproval, chunk,
        on_conflict: on_conflict,
        conflict_target: [:build_id, :media_ref]
      )
    end)

    :ok
  rescue
    error ->
      Logger.warning("memory_approval write failed: #{inspect(error)}")
      :error
  end

  @doc """
  Split media items into `{approved, pending}` against a set of refs. Pure, so
  the desk count and the album read the same function and cannot drift.

  An item with no usable id can never be approved (there is nothing to key an
  approval on), so it counts as pending — private to whoever added it. That is
  the safe direction to fail, and it is why `parse_items` hands back the row's
  own id rather than dropping it.
  """
  def partition(items, approved) when is_list(items) do
    Enum.split_with(items, fn item ->
      ref = is_map(item) && Map.get(item, "id")
      is_binary(ref) and ref != "" and MapSet.member?(approved, ref)
    end)
  end

  def partition(_items, _approved), do: {[], []}

  @doc """
  `partition/2` with the not-approved half split in two:
  `{approved, waiting, hidden}`. Pure, for the same reason.

  WAITING is what nobody has decided about; HIDDEN is what a host decided to
  keep back. Only the first is something the desk should ask about — a
  declined photograph counted as waiting would sit on the desk for ever.
  An id-less item waits, as in `partition/2`: nothing can key a decision on it.
  """
  def triage(items, approved, hidden) when is_list(items) do
    {shown, rest} = partition(items, approved)

    {kept_back, waiting} =
      Enum.split_with(rest, fn item ->
        ref = is_map(item) && Map.get(item, "id")
        is_binary(ref) and ref != "" and MapSet.member?(hidden, ref)
      end)

    {shown, waiting, kept_back}
  end

  def triage(_items, _approved, _hidden), do: {[], [], []}
end
