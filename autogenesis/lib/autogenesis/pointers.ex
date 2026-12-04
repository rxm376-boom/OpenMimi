defmodule Autogenesis.Pointers do
  @moduledoc """
  THE ONE-LINE POINTERS, AND WHETHER THE PAGE STILL DRAWS WHAT THEY READ.

  `claims`, `agenda` and `poll` are top-level AST keys the platform READS and
  never writes: they name a list of rows somewhere in the page's own state or
  collections, and say which field is the item, who holds it, when it happens.
  Everything downstream reads through them — the coverage watcher, the desk's
  unclaimed rows, the per-person day-before line, the brief, the .ics.

  ## Why this module exists (UX-AUDIT-9 M1)

  A pointer is a TOP-LEVEL KEY, not a node. So deleting the block that RENDERS
  a list left the pointer valid and the rows in place, and every consumer kept
  reading it. A host who tidied a cluttered page away got an event where:

    * the bring list was gone for every guest, on publish, with no dialog;
    * the desk still said three things were unclaimed;
    * the coverage watcher still warned that a vegetarian was coming;
    * and the day-before push still told Jo not to forget the salad.

  Jo, told to bring the salad, opened the event to check and found nothing
  there. That is the exact failure `Commitments` exists to prevent — "the thing
  that actually sinks an event is one person forgetting the one thing they took
  on" — caused by the platform itself.

  A POINTER THE PAGE NO LONGER SHOWS IS A POINTER THE PLATFORM SHOULD STOP
  READING. The rows are untouched (nothing here deletes a record); what stops
  is Mimi organising something nobody can look at.

  ## The headline stat, and the one declaration this never touches

  DAYS-AND-SLOTS-PLAN §D (Sep 29 2026): the `pulse` is read the same way.
  "12 of 20 spots filled" headlines the event on home; once the block that
  fills those spots is gone from the page, the number is a frozen fact about
  a list nobody can see, so a pulse whose every `$state` key has left the
  page stops being read too. A key the PLATFORM keeps (a `*_target` mirror –
  the headcount, the locked date) is always live, so a pulse over only those
  is never dropped.

  The `memories` declaration is EXEMPT, deliberately: the platform draws the
  memory itself (the memory screen, the wall), so the page is not its only
  surface, and dropping it would hide pictures that are still there.

  ## The reading test, and which way it leans

  A source is "still drawn" when its name is reachable from what the page
  RENDERS — the screens of the base tree and of every audience fork — either
  directly or through a `derived_keys` chain. The chain matters and is not a
  nicety: `band-practice` renders `$state.gear_board`, a derivation whose
  source is `gear`, which is what the pointer names. Reading the screens alone
  would call a perfectly good page orphaned.

  ACTIONS ARE NOT READ, deliberately. Deleting a block leaves its actions in
  the tree, so counting them as "drawn" would mean no pointer is ever orphaned
  and this module would do nothing at all.

  LENIENT ON PURPOSE. Keeping a pointer nothing draws costs exactly what today
  already costs. Dropping one that is still live would silently stop the
  platform chasing a list that is on the page — the same failure, caused from
  the other side. So every ambiguity resolves to "still drawn": any of a
  pointer's sources surviving keeps the whole pointer, and identifiers are
  matched loosely.
  """

  require Logger

  alias Autogenesis.Audiences

  @pointers ~w(claims agenda poll pulse)
  # The pointers that may be a LIST of entries, each orphaned on its own.
  @list_pointers ~w(poll claims)

  @doc "The pointer keys the platform reads."
  def all, do: @pointers

  @doc """
  Every source key each DECLARED pointer reads, as `%{pointer => [source]}`.
  Pointers that are absent or malformed simply do not appear. `poll` is a
  list of votes (COMPONENT-CONTRACT-PLAN §3b), and `claims` may be a list of
  lists (DAYS-AND-SLOTS-PLAN §B7); their sources are every entry's.
  """
  def sources(ast) when is_map(ast) do
    ast
    |> units()
    |> Enum.group_by(fn {name, _i, _srcs} -> name end, fn {_name, _i, srcs} -> srcs end)
    |> Map.new(fn {name, lists} -> {name, lists |> Enum.concat() |> Enum.uniq()} end)
  end

  def sources(_), do: %{}

  # Each thing that can be orphaned on its own: a map pointer whole, and each
  # entry of a list pointer by itself – deleting the film poll's block leaves
  # the place vote still drawn, and only the film poll stops being read; the
  # same for one of several claim lists (the shifts gone, the bring list kept).
  defp units(ast) do
    Enum.flat_map(@pointers, fn name ->
      case Map.get(ast, name) do
        s when is_binary(s) and name == "pulse" ->
          pulse_unit(ast, s)

        %{} = spec ->
          unit(name, nil, spec)

        entries when is_list(entries) and name in @list_pointers ->
          entries |> Enum.with_index() |> Enum.flat_map(fn {e, i} -> if is_map(e), do: unit(name, i, e), else: [] end)

        _ ->
          []
      end
    end)
  end

  # The pulse's sources are the `$state` keys it names, less the ones the
  # platform keeps itself (any `*_target` mirror on the page). None left: it
  # can never be orphaned.
  defp pulse_unit(ast, template) do
    mirrored = mirrored_keys(ast)

    named =
      ~r/\$state\.([A-Za-z0-9_]+)/
      |> Regex.scan(template)
      |> Enum.map(fn [_, k] -> k end)
      |> Enum.uniq()
      |> Enum.reject(&MapSet.member?(mirrored, &1))

    # A pulse usually names a COUNT – a derived key nothing draws itself – so
    # its sources are the lists that count is taken over, however many hops
    # down: "12 of 20 spots filled" is live while the spots are on the page.
    keys = named |> MapSet.new() |> expand(derived_specs(ast)) |> MapSet.to_list()

    if named == [], do: [], else: [{"pulse", nil, keys}]
  end

  defp derived_specs(ast) do
    [Audiences.base(ast) | Map.values(Audiences.forks(ast))]
    |> Enum.reduce(%{}, fn t, acc -> Map.merge(acc, Map.get(t, "derived_keys") || %{}) end)
  end

  defp mirrored_keys(ast), do: ast |> mirrored([]) |> MapSet.new()

  defp mirrored(%{} = m, acc) do
    Enum.reduce(m, acc, fn
      {k, v}, a when is_binary(k) and is_binary(v) ->
        if String.ends_with?(k, "_target"), do: [String.replace_prefix(v, "$state.", "") | a], else: a

      {_k, v}, a ->
        mirrored(v, a)
    end)
  end

  defp mirrored(l, acc) when is_list(l), do: Enum.reduce(l, acc, &mirrored/2)
  defp mirrored(_, acc), do: acc

  defp unit(name, i, spec) do
    case declared_sources(spec) do
      [] -> []
      srcs -> [{name, i, srcs}]
    end
  end

  # `source` on all three; `via.source` is the claims quota shape's fills list,
  # and `votes` is a vote's. A pointer with none of them names nothing and is
  # not this module's business.
  defp declared_sources(spec) do
    via =
      case Map.get(spec, "via") do
        %{} = v -> Map.get(v, "source")
        _ -> nil
      end

    [Map.get(spec, "source"), Map.get(spec, "votes"), via]
    |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))
    |> Enum.uniq()
  end

  @doc """
  The declared pointers whose rows nothing on the page draws any more, as
  `[{pointer, [source]}]`. `[]` on anything unreadable.
  """
  def orphaned(ast) when is_map(ast), do: ast |> orphaned_units() |> Enum.map(fn {name, _i, srcs} -> {name, srcs} end)

  def orphaned(_), do: []

  defp orphaned_units(ast) do
    declared = units(ast)

    if declared == [] do
      []
    else
      drawn = drawn_keys(ast)

      for {_name, _i, srcs} = unit <- declared,
          # ANY surviving source keeps the whole pointer (see the moduledoc's
          # note on which way this leans). A quota claim whose fills list is
          # still on the page is still a live list.
          not Enum.any?(srcs, &MapSet.member?(drawn, &1)),
          do: unit
    end
  rescue
    e ->
      Logger.warning("Pointers.orphaned failed: #{Exception.message(e)}")
      []
  end

  @doc """
  Drop every orphaned pointer. Returns `{ast, dropped}` where `dropped` is
  `[{pointer, [source]}]` — empty, and the AST untouched, when there is
  nothing to drop.
  """
  def prune(ast) when is_map(ast) do
    case orphaned_units(ast) do
      [] ->
        {ast, []}

      dropped ->
        # An entry comes out of its list by itself; the list goes when the
        # last one does, so an empty `poll` or `claims` never reads as a
        # declaration.
        pruned =
          dropped
          |> Enum.reject(fn {_name, i, _} -> is_integer(i) end)
          |> Enum.reduce(ast, fn {name, _, _}, acc -> Map.delete(acc, name) end)
          |> then(fn acc ->
            Enum.reduce(@list_pointers, acc, fn name, a ->
              drop_entries(a, name, for({^name, i, _} <- dropped, is_integer(i), do: i))
            end)
          end)

        {pruned, Enum.map(dropped, fn {name, _i, srcs} -> {name, srcs} end)}
    end
  rescue
    e ->
      Logger.warning("Pointers.prune failed: #{Exception.message(e)}")
      {ast, []}
  end

  def prune(ast), do: {ast, []}

  defp drop_entries(ast, _name, []), do: ast

  defp drop_entries(ast, name, indexes) do
    kept =
      ast
      |> Map.get(name, [])
      |> Enum.with_index()
      |> Enum.reject(fn {_e, i} -> i in indexes end)
      |> Enum.map(&elem(&1, 0))

    if kept == [], do: Map.delete(ast, name), else: Map.put(ast, name, kept)
  end

  @doc """
  The same for a raw AST JSON string, which is the shape the publish path
  holds. Re-encodes ONLY when something was dropped, so an ordinary publish
  pays nothing but the read.
  """
  def prune_json(json) when is_binary(json) do
    with {:ok, ast} <- Jason.decode(json),
         {pruned, [_ | _] = dropped} <- prune(ast),
         {:ok, out} <- Jason.encode(pruned) do
      {out, dropped}
    else
      _ -> {json, []}
    end
  rescue
    _ -> {json, []}
  end

  def prune_json(json), do: {json, []}

  # ── what the page draws ────────────────────────────────────────────────────

  # Every identifier reachable from the rendered screens of every surface,
  # expanded through the derivation graph until it stops growing.
  @doc "Identifiers reachable from rendered surfaces, including the sources of displayed derivations."
  def drawn_keys(ast) do
    trees = [Audiences.base(ast) | Map.values(Audiences.forks(ast))]

    seed =
      trees
      |> Enum.flat_map(fn t -> identifiers(Map.get(t, "screens") || Map.get(t, "ui")) end)
      |> MapSet.new()

    derived =
      Enum.reduce(trees, %{}, fn t, acc ->
        Map.merge(acc, Map.get(t, "derived_keys") || %{})
      end)

    expand(seed, derived)
  end

  # A derived key the page draws pulls in everything ITS spec names, which may
  # in turn be another derived key. Fixpoint rather than one hop: a chain of
  # two derivations over a claims source is ordinary, and stopping early would
  # read as orphaned.
  defp expand(set, derived) when map_size(derived) == 0, do: set

  defp expand(set, derived) do
    next =
      Enum.reduce(derived, set, fn {name, spec}, acc ->
        if MapSet.member?(acc, name),
          do: MapSet.union(acc, MapSet.new(identifiers(spec))),
          else: acc
      end)

    if MapSet.size(next) == MapSet.size(set), do: set, else: expand(next, derived)
  end

  # Every word-ish token in every string in a subtree, keys included. A binding
  # is "$state.gear_board" and a collection reference is a bare "gear", so both
  # spellings have to fall out of the same pass — splitting on non-word
  # characters is what makes "$state.gear_board" yield `gear_board`.
  defp identifiers(term), do: term |> collect_strings([]) |> Enum.flat_map(&tokens/1)

  defp collect_strings(s, acc) when is_binary(s), do: [s | acc]

  defp collect_strings(m, acc) when is_map(m) do
    Enum.reduce(m, acc, fn {k, v}, a -> collect_strings(v, collect_strings(k, a)) end)
  end

  defp collect_strings(l, acc) when is_list(l), do: Enum.reduce(l, acc, &collect_strings/2)
  defp collect_strings(_, acc), do: acc

  defp tokens(s), do: String.split(s, ~r/[^A-Za-z0-9_]+/, trim: true)
end
