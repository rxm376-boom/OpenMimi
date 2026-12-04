defmodule Autogenesis.GroupPicks do
  @moduledoc """
  THE GROUP PICKS — "the group picks the day / the night / the place", made
  true on the page by the platform rather than by asking the model.

  A host can say the group decides at three moments: on the create sheet,
  on the wait screen's confirm while the page is still being written, and on
  the details sheet of an event that has been live for weeks. Before this,
  only the first reached the page, and only if the model obliged — the other
  two changed a column and left a page with no way to vote, while the desk
  offered a card that started another generation to fix it.

  So the answer is one pure function over the page, asked at every door:

    * `wanted/1`  — which votes this event owes, read off PLATFORM facts only
      (the lifecycle and the declared place vote), never off the tree.
    * `ensure/2`  — splice each owed vote that the page does not already carry
      directly under the page's OPENING, through the same
      `Draft.apply_node_op/5` insert an owner's add-block uses. It is an active
      to-do, so it goes where the eye lands; a host who disagrees moves it in
      edit mode like any other block.
    * `retract/3` — take back a vote WE put there, when the event stops owing
      it. Only ours (tracked by nid in the build store): a model-written poll is
      woven into its page's copy and is not the platform's to pull out.

  `sync/3` applies both to a live event and ships the result the way a quick
  publish ships — a version row (so it is one undo), one smoke pass with no
  LLM, and the hot-swap broadcast.

  `reconcile_json/2` is the fourth door, for VERSION HISTORY (Sep 16 2026,
  owner's call): a restored version protects the page, never the facts, so
  after any restore the votes the current facts owe are put back and the ones
  they no longer owe come out, whatever the stale record says. Our votes are
  recognised from the tree itself (`platform_votes/2`), so a restore is never
  read as the host deleting one. A restore does not ask about answers either:
  undoing a fact is its own explicit act, and a page version is not one.

  WHAT A VOTE IS NEVER RETRACTED OVER: votes. Once anybody has voted, taking the
  block away destroys their answers, so `sync/3` refuses with the count and the
  caller asks the host once (`confirm_retract: true`).
  """

  require Logger

  alias Autogenesis.{Builds, Collections, Sandbox}
  alias Autogenesis.Builds.Draft
  alias Autogenesis.Sandbox.Store

  @store_key "group_picks"

  @template %{
    "day" => "group_pick_day",
    "night" => "group_pick_night",
    "place" => "group_pick_place"
  }

  # A block that IS the opening: the vote goes after it. Anything else first on
  # the page means the page opens on content, and the platform's own artwork
  # band (drawn by the renderer above the tree) is the opening instead — so the
  # vote goes first.
  @opening_types ~w(Band Hero PageHeader NextUp)

  # ── what the event owes ───────────────────────────────────────────────────

  @doc """
  The votes this event owes, from its platform facts alone — a pure read of
  the row, so the facts table and the desk can ask it on a list path.
  """
  def wanted(build) do
    # ROUND-DAY-PLAN: a vote only where GUESTS pick the day. An undecided
    # event whose host will announce it owes no poll, and a series whose
    # guests vote each round's day owes the day vote, round after round.
    time =
      cond do
        not Sandbox.Build.guests_vote?(build) -> []
        Map.get(build, :lifecycle) == "recurring" -> ["day"]
        Sandbox.Build.tbd_target(build) == "recurring" -> ["night"]
        true -> ["day"]
      end

    time ++ if(place_vote?(build), do: ["place"], else: [])
  end

  @doc "Is this event's day vote a vote on each ROUND's day (a floating series)?"
  def round_vote?(build), do: Map.get(build, :lifecycle) == "recurring" and Sandbox.Build.guests_vote?(build)

  @doc """
  Is the place still the group's to pick? Declared by the host and not yet
  settled: a place with a name on the row has been locked in or typed, and
  either way nobody is voting on it any more.
  """
  def place_vote?(build), do: Map.get(build, :place_vote) == true and not venue_set?(build)

  @doc """
  Would these facts take away a vote people have already answered? Asked
  BEFORE the write, against the event as it would be — `next` carries the
  prospective lifecycle, param, location and place_vote (a key left out is
  unchanged). Returns `{kind, count}` or nil.
  """
  def votes_at_stake(%{id: id, raw_code: raw} = build, next)
      when is_integer(id) and is_binary(raw) and is_map(next) do
    with {:ok, ast} when is_map(ast) <- Jason.decode(raw) do
      owed = wanted(Map.merge(build, next))
      stale = stale_votes(ast, owed, Map.get(state(id), "inserted") || %{})
      unconfirmed_votes(id, ast, stale, [])
    else
      _ -> nil
    end
  end

  def votes_at_stake(_build, _next), do: nil

  defp venue_set?(build) do
    case Map.get(build, :location) do
      %{"name" => n} when is_binary(n) and n != "" -> true
      _ -> false
    end
  end

  @doc """
  Record (or clear) the host's place-vote declaration. The one writer of the
  column; the page follows at the next `sync/3` or `ensure_generated/2`.
  """
  def declare_place_vote(build_id, on?) when is_integer(build_id) and is_boolean(on?) do
    import Ecto.Query

    from(b in Sandbox.Build, where: b.id == ^build_id)
    |> Autogenesis.Repo.update_all(set: [place_vote: on?])

    :ok
  end

  # MULTIDAY-PLAN §5: an event that runs several days, the group picks which
  # (`Build.tbd_several?/1`). The same day vote – same section, same title, so
  # the legacy signature still reads it – whose DatePoll is told its
  # candidates are runs of days: `ranges` makes the host's "Edit dates" add a
  # weekend first, and the poll asks the question in those words.
  defp several_days(%{"children" => children} = section) when is_list(children) do
    Map.put(section, "children", Enum.map(children, fn
      %{"type" => "DatePoll"} = poll -> Map.merge(poll, %{"ranges" => true, "title" => "Which days work?"})
      other -> other
    end))
  end

  defp several_days(section), do: section

  defp several_opts(build), do: [several: Sandbox.Build.tbd_several?(build), round: round_vote?(build), build: build]

  # ROUND-DAY-PLAN §3: the same day vote, asked of each ROUND. It hides while
  # the round has its day (`$context.event.date` is set from the lock to the
  # day itself), so the page is not asking a question that has been answered;
  # the platform re-opens it with the next round's days (`open_round/1`).
  defp round_days(%{} = section) do
    section
    |> Map.merge(%{"title" => "When's the next one?", "hidden_when" => "$context.event.date"})
    |> Map.update("children", [], fn children ->
      Enum.map(children, fn
        %{"type" => "DatePoll"} = poll -> Map.put(poll, "title", "Vote for the day")
        other -> other
      end)
    end)
  end

  # ── the tree ──────────────────────────────────────────────────────────────

  @doc "Does the page already carry an instrument for this vote?"
  def present?(ast, "day"), do: has_type?(ast, "DatePoll")
  def present?(ast, "night"), do: has_type?(ast, "AvailabilityGrid")

  # The place vote is a PlaceVote now (owner, Sep 25 2026 – a platform
  # primitive). A page from before carries a pointer vote that settles the
  # place instead, and that still counts, so it is never given a second one.
  # (A poll on the film is not a place vote: only the one that settles the
  # place counts – COMPONENT-CONTRACT-PLAN §3b.)
  def present?(ast, "place"), do: Autogenesis.PlaceVote.present?(ast) or Autogenesis.Poll.place_spec(ast) != nil

  @doc """
  Splice every owed vote the page lacks under its opening. Returns
  `{ast, inserted}` where `inserted` maps kind → what the insert added (the
  section's nid and the names it brought), for `retract/3` to take back.
  Kinds that cannot land are skipped and logged — a missing vote is never
  worth failing a build over.
  """
  def ensure(ast, kinds, opts \\ []) when is_map(ast) and is_list(kinds) do
    Enum.reduce(kinds, {ast, %{}}, fn kind, {acc, added} ->
      if present?(acc, kind) do
        {acc, added}
      else
        case insert(acc, kind, opts) do
          {:ok, next, record} ->
            {next, Map.put(added, kind, record)}

          :error ->
            Logger.warning("GroupPicks: could not place the #{kind} vote")
            {acc, added}
        end
      end
    end)
  end

  defp insert(ast, kind, opts) do
    with {:ok, screen} <- initial_screen(ast),
         children when is_list(children) <- get_in(ast, ["screens", screen, "children"]),
         idx = opening_index(children),
         {:ok, next} <-
           Draft.apply_node_op(ast, "insert", ["screens", screen, "children", idx], @template[kind], %{}) do
      # THE SIGNATURE. The section's nid carries the kind under a stable
      # prefix, so a vote is recognisable as the platform's from the TREE
      # alone — a restored version whose store record is long gone still says
      # whose block it is. `NodeIdentity.stamp/1` only fills missing nids, so
      # the prefix survives every edit-mode op and every matched evolve.
      placed = get_in(next, ["screens", screen, "children"])
      node = Enum.at(placed, idx)
      node = Map.put(node, "nid", nid_prefix(kind) <> to_string(node["nid"]))
      node = if kind == "day" and Keyword.get(opts, :several) == true, do: several_days(node), else: node
      node = if kind == "day" and Keyword.get(opts, :round) == true, do: round_days(node), else: node
      next = put_in(next, ["screens", screen, "children"], List.replace_at(placed, idx, node))

      next =
        if kind == "day" and Keyword.get(opts, :round) == true and is_map(Keyword.get(opts, :build)),
          do: seed_round_days(next, node, Keyword.get(opts, :build)),
          else: next

      {:ok, next, record(ast, next, node)}
    else
      _ -> :error
    end
  end

  defp initial_screen(ast) do
    screens = Map.get(ast, "screens")
    initial = Map.get(ast, "initial_screen")

    cond do
      not is_map(screens) or map_size(screens) == 0 -> :error
      is_binary(initial) and Map.has_key?(screens, initial) -> {:ok, initial}
      true -> {:ok, screens |> Map.keys() |> Enum.sort() |> hd()}
    end
  end

  @doc false
  def opening_index([%{"type" => t} | _]) when t in @opening_types, do: 1
  def opening_index(_), do: 0

  # What the insert brought, by name, so a retraction removes exactly that.
  defp record(before, after_ast, node) do
    added = fn key ->
      Map.keys(Map.get(after_ast, key) || %{}) -- Map.keys(Map.get(before, key) || %{})
    end

    %{
      "nid" => node["nid"],
      "actions" => added.("actions"),
      "derived_keys" => added.("derived_keys"),
      "schemas" => added.("schemas"),
      "local" => added.("local"),
      "state" => added.("state"),
      "on_mount" => (Map.get(after_ast, "on_mount") || []) -- (Map.get(before, "on_mount") || []),
      # The votes it declared, by the options list that names each one: the
      # page may carry other votes of its own, and those are not ours.
      "polls" => vote_sources(after_ast) -- vote_sources(before)
    }
  end

  defp vote_sources(ast), do: Enum.map(Autogenesis.Poll.specs(ast), & &1.source)

  # Take the votes a record names out of the page's list, and the list with
  # the last of them.
  defp drop_polls(ast, []), do: ast

  defp drop_polls(ast, sources) do
    case Map.get(ast, "poll") do
      entries when is_list(entries) ->
        case Enum.reject(entries, fn e -> is_map(e) and e["source"] in sources end) do
          [] -> Map.delete(ast, "poll")
          kept -> Map.put(ast, "poll", kept)
        end

      _ ->
        ast
    end
  end

  @doc """
  Take back a vote the platform inserted. `record` is what `ensure/2`
  returned for it. A section the host has since deleted is simply gone.
  """
  def retract(ast, record) when is_map(ast) and is_map(record) do
    ast = remove_nid(ast, record["nid"])

    ast =
      Enum.reduce(~w(actions derived_keys schemas local state), ast, fn key, acc ->
        case Map.get(acc, key) do
          %{} = m -> Map.put(acc, key, Map.drop(m, record[key] || []))
          _ -> acc
        end
      end)

    ast =
      case Map.get(ast, "on_mount") do
        l when is_list(l) -> Map.put(ast, "on_mount", l -- (record["on_mount"] || []))
        _ -> ast
      end

    drop_polls(ast, record["polls"] || [])
  end

  # The section comes off, but only the vote in it is ours: anything else in
  # its children the host put there in edit mode ("Add under the vote", a
  # drag), and it stays on the page where the section stood. Walk, Journey 34
  # (Oct 3 2026): an RSVP dropped in under the date vote went with it at the
  # lock-in, and the trip lost the one place guests say they're coming.
  defp remove_nid(data, nid) when is_binary(nid) do
    case data do
      %{} = m ->
        Map.new(m, fn {k, v} -> {k, remove_nid(v, nid)} end)

      l when is_list(l) ->
        Enum.flat_map(l, fn
          %{"nid" => ^nid} = section -> section |> hosts_own() |> Enum.map(&remove_nid(&1, nid))
          other -> [remove_nid(other, nid)]
        end)

      other ->
        other
    end
  end

  defp remove_nid(data, _), do: data

  # The vote instruments the insert templates put in a section; every other
  # child is the host's.
  @instruments ~w(DatePoll AvailabilityGrid PlaceVote PlaceInput)

  defp hosts_own(%{"children" => children}) when is_list(children),
    do: Enum.reject(children, &match?(%{"type" => t} when t in @instruments, &1))

  defp hosts_own(_), do: []

  defp has_type?(ast, type) do
    walk = fn
      _walk, %{"type" => ^type}, _acc -> true
      walk, m, acc when is_map(m) -> Enum.reduce_while(Map.values(m), acc, &halt(walk.(walk, &1, &2)))
      walk, l, acc when is_list(l) -> Enum.reduce_while(l, acc, &halt(walk.(walk, &1, &2)))
      _walk, _, acc -> acc
    end

    walk.(walk, Map.take(ast, ["screens", "ui"]), false)
  end

  defp halt(true), do: {:halt, true}
  defp halt(acc), do: {:cont, acc}

  # ── whose block is it, read off the tree ──────────────────────────────────
  #
  # The store record says which vote WE put on the page, but a record is a
  # memory of one tree, and version history hands the page a different tree:
  # a restore can bring back a vote whose record was dropped long ago, or take
  # away one whose record is still there. So a vote is also recognisable from
  # the tree, by either of two signatures:
  #
  #   1. the nid prefix `gp_<kind>_` stamped at insert (every vote placed
  #      since the restore fix), or the nid the record already names;
  #   2. LEGACY, for votes placed before the prefix: the exact section the
  #      template builds — a Section eyebrowed "Still open" with the template's
  #      own title, holding that kind's instrument. A host who retitled it has
  #      made it theirs, and it is left alone. A model-written poll matches
  #      neither and is never the platform's to move.
  #
  # The titles are the ones `InsertTemplates.build("group_pick_*")` writes.
  # The place's instrument is a PlaceVote since Sep 25 2026; a section placed
  # before holds the pointer vote's PlaceInput, and is still ours.
  @titles %{
    "day" => {"When are we doing this?", "DatePoll"},
    "night" => {"Which night works every time?", "AvailabilityGrid"},
    "place" => {"Where should we go?", ["PlaceVote", "PlaceInput"]}
  }

  defp nid_prefix(kind), do: "gp_" <> kind <> "_"

  @doc """
  Every platform vote section in the page's `screens`/`ui`, as `{kind, node}`
  in document order. `known` is the store's `inserted` record (kind → record),
  whose nids also count as ours.
  """
  def platform_votes(ast, known \\ %{}) when is_map(ast) do
    ast
    |> Map.take(["screens", "ui"])
    |> collect_sections([])
    |> Enum.reverse()
    |> Enum.flat_map(fn node ->
      case vote_kind(node, known) do
        nil -> []
        kind -> [{kind, node}]
      end
    end)
  end

  defp collect_sections(data, acc) do
    case data do
      %{"type" => "Section"} = m -> Enum.reduce(Map.values(m), [m | acc], &collect_sections/2)
      %{} = m -> Enum.reduce(Map.values(m), acc, &collect_sections/2)
      l when is_list(l) -> Enum.reduce(l, acc, &collect_sections/2)
      _ -> acc
    end
  end

  defp vote_kind(%{"nid" => nid} = node, known) when is_binary(nid) do
    Enum.find(Map.keys(@titles), fn kind ->
      String.starts_with?(nid, nid_prefix(kind)) or match?(%{^kind => %{"nid" => ^nid}}, known)
    end) || legacy_kind(node)
  end

  defp vote_kind(node, _known), do: legacy_kind(node)

  defp legacy_kind(%{"eyebrow" => "Still open", "title" => title} = node) do
    Enum.find_value(@titles, fn {kind, {t, instruments}} ->
      if t == title and Enum.any?(List.wrap(instruments), &find_type(Map.get(node, "children"), &1)), do: kind
    end)
  end

  defp legacy_kind(_), do: nil

  @doc """
  The record `ensure/2` would have kept for a platform vote section, rebuilt
  from the tree: the section's nid and every name it brought. The names are
  the ones the section reads (`$state.` / `$local.` references and the action
  and collection props), closed over what those read in turn (derived keys'
  sources, actions' collections and targets), plus the mount-time loads that
  touch nothing else. Every one was allocated fresh against the whole page at
  insert, so none of them is the page's own.
  """
  def derive_record(ast, %{} = node) do
    actions = Map.get(ast, "actions") || %{}
    derived = Map.get(ast, "derived_keys") || %{}

    names = node |> direct_refs() |> close_names(actions, derived)

    loads =
      actions
      |> Enum.filter(fn {name, action} ->
        touched = action_names(action)
        not MapSet.member?(names, name) and touched != [] and Enum.all?(touched, &MapSet.member?(names, &1))
      end)
      |> Enum.map(&elem(&1, 0))

    names = MapSet.union(names, MapSet.new(loads))
    within = fn key -> (Map.get(ast, key) || %{}) |> Map.keys() |> Enum.filter(&MapSet.member?(names, &1)) |> Enum.sort() end
    mine = within.("actions")

    polls =
      for spec <- Autogenesis.Poll.specs(ast),
          MapSet.member?(names, spec.source) or MapSet.member?(names, spec.votes),
          do: spec.source

    %{
      "nid" => node["nid"],
      "actions" => mine,
      "derived_keys" => within.("derived_keys"),
      "schemas" => within.("schemas"),
      "local" => within.("local"),
      "state" => within.("state"),
      "on_mount" => Enum.filter(Map.get(ast, "on_mount") || [], &(&1 in mine)),
      "polls" => polls
    }
  end

  @ref_props ~w(collection date_target slot_target action_id mark_action unmark_action)

  defp direct_refs(data, acc \\ MapSet.new()) do
    case data do
      %{} = m ->
        Enum.reduce(m, acc, fn
          {k, v}, a when k in @ref_props and is_binary(v) -> MapSet.put(a, v)
          {_k, v}, a -> direct_refs(v, a)
        end)

      l when is_list(l) ->
        Enum.reduce(l, acc, &direct_refs/2)

      s when is_binary(s) ->
        ~r/\$(?:state|local)\.([A-Za-z0-9_]+)/
        |> Regex.scan(s)
        |> Enum.reduce(acc, fn [_, name], a -> MapSet.put(a, name) end)

      _ ->
        acc
    end
  end

  defp close_names(names, actions, derived) do
    grown =
      Enum.reduce(names, names, fn name, acc ->
        more =
          case {Map.get(derived, name), Map.get(actions, name)} do
            {%{} = d, _} -> Enum.filter([d["source"], d["lookup_source"]], &is_binary/1)
            {_, %{} = a} -> action_names(a)
            _ -> []
          end

        MapSet.union(acc, MapSet.new(more))
      end)

    if MapSet.equal?(grown, names), do: names, else: close_names(grown, actions, derived)
  end

  # The collections and state targets an action touches, through a sequence.
  defp action_names(%{"steps" => steps}) when is_list(steps), do: Enum.flat_map(steps, &action_names/1)

  defp action_names(%{} = a),
    do: Enum.filter([a["collection"], a["target"]], &(is_binary(&1) and &1 != ""))

  defp action_names(_), do: []

  @doc """
  THE RESTORE DOOR, pure. A page version has just become the current tree
  (live, or the open draft) and the facts win: every platform vote the
  current facts no longer owe comes out, every owed vote the tree lacks goes
  in, and the record is rebuilt from what the tree actually carries. Unlike
  `sync/3` it never reads a tracked vote missing from the tree as "the host
  deleted it" — the tree came from history, not from an edit — and it never
  asks about answers: the owner's call is that version history protects the
  page, not the facts. Returns `{ast, inserted}`.
  """
  def restore(ast, owed, known \\ %{}) when is_map(ast) and is_list(owed) do
    found = Enum.map(platform_votes(ast, known), fn {kind, node} -> {kind, derive_record(ast, node)} end)

    without =
      Enum.reduce(found, ast, fn {kind, rec}, acc ->
        if kind in owed, do: acc, else: retract(acc, rec)
      end)

    kept =
      found
      |> Enum.filter(fn {kind, _} -> kind in owed end)
      |> Enum.reverse()
      |> Map.new()

    {next, added} = ensure(without, owed -- Map.keys(kept))
    {next, Map.merge(kept, added)}
  end

  # ── a page being generated ────────────────────────────────────────────────

  @doc """
  The generation door: splice what the row owes into a freshly written page
  and remember what went in. Runs on the JSON the pipeline is about to
  persist, re-reading the row, so a host who switched to "the group picks"
  while the page was being written still gets the vote.
  """
  def ensure_generated(build_id, raw_json) when is_integer(build_id) and is_binary(raw_json) do
    with {:ok, ast} when is_map(ast) <- Jason.decode(raw_json),
         build when not is_nil(build) <- Sandbox.get_build(build_id),
         {next, added} when map_size(added) > 0 <- ensure(ast, wanted(build), several_opts(build)) do
      remember(build_id, added)
      Autogenesis.Poll.track_added(build_id, build.owner_id, ast, next, "create")
      Jason.encode!(next)
    else
      _ -> raw_json
    end
  rescue
    e ->
      Logger.error("GroupPicks.ensure_generated failed for #{build_id}: #{Exception.message(e)}")
      raw_json
  end

  # ── a live event ──────────────────────────────────────────────────────────

  @doc """
  Bring a live event's page in line with what it owes. Returns
  `:ok`, `{:votes, kind, count}` when retracting would throw away answers and
  the caller has not confirmed, or `{:error, reason}`.

  A build still generating is left alone: `ensure_generated/2` reads the row
  when the page lands. An open edit draft takes the change too, so the owner's
  next publish does not quietly undo it.
  """
  def sync(build_id, user_id, opts \\ []) when is_integer(build_id) do
    build = Sandbox.get_build(build_id)

    with %{raw_code: raw} when is_binary(raw) and raw not in ["", "bad_code"] <- build,
         {:ok, ast} when is_map(ast) <- Jason.decode(raw) do
      mine = Map.get(state(build_id), "inserted") || %{}
      stale = stale_votes(ast, wanted(build), mine)

      # A HOST WHO DELETED OUR VOTE MEANT IT. A kind we inserted whose section
      # is no longer on the page was removed in edit mode, and putting it back
      # on the next unrelated facts save would be the platform arguing with
      # them. The record stays until the event stops owing the vote, so saying
      # "the group picks" again later is a fresh ask and lands a fresh vote.
      owed =
        Enum.reject(wanted(build), fn kind ->
          case mine[kind] do
            %{"nid" => nid} -> find_nid(ast, nid) == nil
            _ -> false
          end
        end)

      case unconfirmed_votes(build_id, ast, stale, opts) do
        {kind, n} ->
          {:votes, kind, n}

        nil ->
          without = Enum.reduce(stale, ast, fn {_k, rec}, acc -> retract(acc, rec) end)
          {next, added} = ensure_live(build_id, without, owed, several_opts(build))

          if next == ast do
            :ok
          else
            with :ok <- ship(build, next, prompt_for(added, stale), user_id) do
              forget(build_id, Enum.map(stale, &elem(&1, 0)))
              remember(build_id, added)
              Autogenesis.Poll.track_added(build_id, user_id || build.owner_id, ast, next, "platform")
              carry_into_draft(build_id, next, stale, added)
              # A round's vote lands with the days left in the round.
              if Map.has_key?(added, "day"), do: open_round(build_id)
              # …and the place's asks count from the day its vote lands.
              if Map.has_key?(added, "place"),
                do: Autogenesis.AutoChase.mark_place_since(build_id, Autogenesis.Occurrence.event_today(build))
              :ok
            end
          end
      end
    else
      _ -> :ok
    end
  end

  # The votes the facts no longer owe, each with the record that describes it
  # IN THIS TREE. A record is a memory of one tree; after a restore (or with a
  # draft open, whose tree the record may have been rebuilt from) the section
  # on this page can be a different instance of the same vote, or one the
  # record never knew. Where the tree carries a platform vote of the kind, the
  # record is rebuilt from it; otherwise the stored record stands, which keeps
  # "the host deleted it" exactly as it was.
  defp stale_votes(ast, owed, mine) do
    found = ast |> platform_votes(mine) |> Enum.reverse() |> Map.new()

    for kind <- Enum.uniq(Map.keys(mine) ++ Map.keys(found)), kind not in owed do
      case found do
        %{^kind => node} -> {kind, derive_record(ast, node)}
        _ -> {kind, mine[kind]}
      end
    end
  end

  @doc """
  The restore door for a page version about to become current (`select_version`,
  live or into the draft): `restore/3` against the event's facts, with the
  record REPLACED by what the restored tree carries. Returns the JSON to write,
  unchanged when nothing was owed or removed or the page does not decode. It
  writes no version row: the host asked for version N, and landing on N is
  what the history sheet's pointer says happened.
  """
  def reconcile_json(build_id, raw_json) when is_integer(build_id) and is_binary(raw_json) do
    with {:ok, ast} when is_map(ast) <- Jason.decode(raw_json),
         build when not is_nil(build) <- Sandbox.get_build(build_id) do
      s = state(build_id)
      {next, inserted} = restore(ast, wanted(build), Map.get(s, "inserted") || %{})
      Store.put_quiet(build_id, @store_key, Map.put(s, "inserted", inserted))
      if next == ast, do: raw_json, else: Jason.encode!(next)
    else
      _ -> raw_json
    end
  rescue
    e ->
      Logger.error("GroupPicks.reconcile_json failed for #{build_id}: #{Exception.message(e)}")
      raw_json
  end

  def reconcile_json(_build_id, raw_json), do: raw_json

  defp unconfirmed_votes(build_id, ast, stale, opts) do
    if Keyword.get(opts, :confirm_retract) == true do
      nil
    else
      Enum.find_value(stale, fn {kind, rec} ->
        case vote_count(build_id, ast, kind, rec) do
          n when n > 0 -> {kind, n}
          _ -> nil
        end
      end)
    end
  end

  @doc false
  def vote_count(build_id, ast, "day", rec) do
    case find_nid(ast, rec["nid"]) do
      %{} = section ->
        case find_type(section, "DatePoll") do
          %{"collection" => c} when is_binary(c) -> count(build_id, c)
          _ -> 0
        end

      _ ->
        0
    end
  end

  def vote_count(build_id, ast, "place", _rec) do
    case {Autogenesis.PlaceVote.collections(ast), Autogenesis.Poll.place_spec(ast)} do
      # The places put up count as answers too: taking the block away loses them.
      {[c | _], _} -> count(build_id, c)
      {[], %{votes: c}} -> count(build_id, c)
      _ -> 0
    end
  end

  def vote_count(build_id, _ast, "night", rec) do
    marks = Enum.find(rec["state"] || [], &String.contains?(&1, "marks"))

    case marks && Builds.StateServer.update(build_id, fn s -> {s, Map.get(s, marks)} end) do
      {:ok, l} when is_list(l) -> length(l)
      _ -> 0
    end
  end

  defp count(build_id, collection) do
    case Collections.count(build_id, collection) do
      n when is_integer(n) -> n
      {:ok, n} when is_integer(n) -> n
      _ -> 0
    end
  rescue
    _ -> 0
  end

  defp find_nid(data, nid) do
    case data do
      %{"nid" => ^nid} = m -> m
      %{} = m -> Enum.find_value(Map.values(m), &find_nid(&1, nid))
      l when is_list(l) -> Enum.find_value(l, &find_nid(&1, nid))
      _ -> nil
    end
  end

  defp find_type(data, type) do
    case data do
      %{"type" => ^type} = m -> m
      %{} = m -> Enum.find_value(Map.values(m), &find_type(&1, type))
      l when is_list(l) -> Enum.find_value(l, &find_type(&1, type))
      _ -> nil
    end
  end

  defp prompt_for(added, stale) do
    names = %{"day" => "day", "night" => "night", "place" => "place"}

    cond do
      map_size(added) > 0 ->
        "Added a vote on the " <> Enum.map_join(Map.keys(added), " and ", &names[&1])

      true ->
        "Removed the vote on the " <> Enum.map_join(stale, " and ", &names[elem(&1, 0)])
    end
  end

  # AN OPEN DRAFT TAKES THE SAME CHANGE, grafted rather than replaced: the
  # draft holds the owner's unpublished edits, so overwriting it with the live
  # tree would throw those away, and leaving it alone would let their next
  # publish quietly drop the vote. The stale sections come out by nid (a draft
  # started from the live page carries its nids), and each new one goes in as
  # the IDENTICAL node and names the live page got, so one record describes
  # both trees.
  defp carry_into_draft(build_id, live, stale, added) do
    with true <- Draft.active?(build_id),
         json when is_binary(json) <- Draft.ast_json(Draft.get(build_id)),
         {:ok, draft} when is_map(draft) <- Jason.decode(json) do
      # The draft may hold another instance of the stale vote (a version
      # picked into it), so each comes out by the record of what IS there.
      in_draft = draft |> platform_votes(Map.new(stale)) |> Enum.reverse() |> Map.new()

      draft =
        Enum.reduce(stale, draft, fn {kind, rec}, acc ->
          case in_draft do
            %{^kind => node} -> retract(acc, derive_record(draft, node))
            _ -> retract(acc, rec)
          end
        end)

      # A vote the draft already carries is not grafted again: it is the one
      # the live page just took from it (`ensure_live/4`), or the draft has
      # an instrument of that kind of its own.
      draft =
        Enum.reduce(added, draft, fn {kind, rec}, acc ->
          if find_nid(acc, rec["nid"]) || present?(acc, kind), do: acc, else: graft(acc, live, rec)
        end)

      Draft.put_ast(build_id, Jason.encode!(draft))
    end

    :ok
  rescue
    e ->
      Logger.error("GroupPicks could not carry the change into the draft for #{build_id}: #{Exception.message(e)}")
      :ok
  end

  defp graft(draft, live, rec) do
    with node when is_map(node) <- find_nid(live, rec["nid"]),
         {:ok, screen} <- initial_screen(draft),
         children when is_list(children) <- get_in(draft, ["screens", screen, "children"]) do
      draft =
        put_in(draft, ["screens", screen, "children"], List.insert_at(children, opening_index(children), node))

      draft =
        Enum.reduce(~w(actions derived_keys schemas local state), draft, fn key, acc ->
          from = Map.take(Map.get(live, key) || %{}, rec[key] || [])
          if from == %{}, do: acc, else: Map.put(acc, key, Map.merge(Map.get(acc, key) || %{}, from))
        end)

      draft =
        case rec["on_mount"] do
          [_ | _] = names -> Map.put(draft, "on_mount", (Map.get(draft, "on_mount") || []) ++ names)
          _ -> draft
        end

      graft_polls(draft, live, rec["polls"] || [])
    else
      _ -> draft
    end
  end

  # The live page's votes the record names, appended to the draft's list
  # beside the host's own (never replacing it).
  defp graft_polls(draft, _live, []), do: draft

  defp graft_polls(draft, live, sources) do
    have = vote_sources(draft)

    add =
      for %{"source" => s} = entry <- List.wrap(Map.get(live, "poll")),
          s in sources and s not in have,
          do: entry

    if add == [], do: draft, else: Map.put(draft, "poll", List.wrap(Map.get(draft, "poll")) ++ add)
  end

  # ── a draft waiting for Save (ONE-PANEL-PLAN §4) ──────────────────────────

  @doc """
  THE PANEL'S DOOR. In Make it yours "the group picks" waits for Save like
  every other setting, but the host is looking at their draft, so the draft
  follows at once. `before` and `after_` are the event as it was and as the
  waiting calls now leave it (`StagedSettings.preview/2`); when what they owe
  differs, the draft's tree gets the vote – or loses one of ours – exactly as
  the live page will at Save.

  Nothing live is touched and nothing is remembered: the vote is ours by its
  nid, and at Save `sync/3` puts THIS node on the live page
  (`ensure_live/4`), so both trees carry one vote and one record describes
  it. Returns the draft's new tree, or nil when nothing changed.
  """
  def follow_in_draft(build, before, after_) do
    owed = wanted(after_)

    with false <- wanted(before) == owed,
         draft when is_map(draft) <- Draft.get(build.id),
         json when is_binary(json) <- Draft.ast_json(draft) || build.raw_code,
         {:ok, ast} when is_map(ast) <- Jason.decode(json) do
      without =
        ast
        |> platform_votes(Map.get(state(build.id), "inserted") || %{})
        |> Enum.reduce(ast, fn {kind, node}, acc ->
          if kind in owed, do: acc, else: retract(acc, derive_record(acc, node))
        end)

      {next, _added} = ensure(without, owed, several_opts(after_))
      if next == ast, do: nil, else: next
    else
      _ -> nil
    end
  rescue
    e ->
      Logger.error("GroupPicks.follow_in_draft failed for #{build.id}: #{Exception.message(e)}")
      nil
  end

  # The live half of `ensure/3`. A vote the host's open draft already carries
  # (the panel put it there while the setting waited) goes onto the live page
  # AS THAT NODE, with the names it brought – so the draft that ships right
  # after Save carries the same vote, not a second one.
  defp ensure_live(build_id, ast, owed, opts) do
    drafted = drafted_votes(build_id)

    {ast, taken} =
      Enum.reduce(owed, {ast, %{}}, fn kind, {acc, taken} ->
        case drafted do
          %{^kind => {draft, node}} ->
            if present?(acc, kind) do
              {acc, taken}
            else
              rec = derive_record(draft, node)
              {graft(acc, draft, rec), Map.put(taken, kind, rec)}
            end

          _ ->
            {acc, taken}
        end
      end)

    {next, added} = ensure(ast, owed -- Map.keys(taken), opts)
    {next, Map.merge(taken, added)}
  end

  defp drafted_votes(build_id) do
    with true <- Draft.active?(build_id),
         json when is_binary(json) <- Draft.ast_json(Draft.get(build_id)),
         {:ok, draft} when is_map(draft) <- Jason.decode(json) do
      draft |> platform_votes() |> Enum.reverse() |> Map.new(fn {kind, node} -> {kind, {draft, node}} end)
    else
      _ -> %{}
    end
  end

  # The quick-publish ship, for a platform-authored change.
  defp ship(build, ast, prompt, user_id) do
    json = Jason.encode!(ast)

    result = Builds.persist_evolution(build, json, prompt, user_id || build.owner_id, smoke: :no_llm)
    Autogenesis.Notifications.revalidate_rules_for_build(build.id)

    Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build.id}", {:build_evolved, result})
    Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_builds_#{build.owner_id}", {:evolution_persisted, result})

    :ok
  rescue
    e ->
      Logger.error("GroupPicks.sync failed to ship for #{build.id}: #{Exception.message(e)}")
      {:error, :ship_failed}
  end

  # ── each round's vote (ROUND-DAY-PLAN §3) ─────────────────────────────────

  @doc """
  The days a round's vote opens with: every day left in the open round, from
  today (the event's own) to its last day. [] when the round already has its
  day, or the event is not a floating series.
  """
  def round_days_left(build, today \\ nil) do
    today = today || Autogenesis.Occurrence.event_today(build)

    case Autogenesis.Occurrence.tba_window(build, today) do
      {first, last} ->
        from = if Date.compare(first, today) == :lt, do: today, else: first
        if Date.compare(from, last) == :gt, do: [], else: Date.range(from, last) |> Enum.map(&Date.to_iso8601/1)

      _ ->
        []
    end
  end

  @doc """
  OPEN THE NEXT ROUND'S VOTE: the platform's day poll gets the days left in
  the round as its candidates and last round's votes are cleared. Called when
  a round closes (a rollover, a call-off, a round that lapsed) and when the
  vote is first put on the page. The host trims or adds days with the poll's
  own Edit dates; nothing is carried from one round to the next.

  A no-op on anything but a floating series whose guests vote.
  """
  def open_round(build_id) when is_integer(build_id) do
    with build when not is_nil(build) <- Sandbox.get_build(build_id),
         true <- round_vote?(build),
         {:ok, ast} when is_map(ast) <- Jason.decode(build.raw_code || ""),
         {"day", node} <- ast |> platform_votes(Map.get(state(build_id), "inserted") || %{}) |> List.keyfind("day", 0),
         %{} = poll <- find_type(node, "DatePoll"),
         "$state." <> key <- to_string(poll["options"]),
         days when days != [] <- round_days_left(build) do
      if is_binary(poll["collection"]), do: Collections.replace_all(build_id, poll["collection"], [])

      with {:ok, next} <-
             Builds.StateServer.update_on(build_id, "internal", fn s ->
               ns = s |> Map.put(key, days) |> then(&if(is_binary(poll["collection"]), do: Map.put(&1, poll["collection"], []), else: &1))
               {ns, ns}
             end) do
        Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build_id}", {:app_state_changed, "internal", next})
      end

      :ok
    else
      _ -> :ok
    end
  rescue
    e ->
      Logger.warning("GroupPicks.open_round failed for #{build_id}: #{Exception.message(e)}")
      :ok
  end

  def open_round(_), do: :ok

  # A page being written gets the open round's days as the poll's SEED, since
  # there is no live state to write yet.
  defp seed_round_days(ast, node, build) do
    with %{} = poll <- find_type(node, "DatePoll"),
         "$state." <> key <- to_string(poll["options"]),
         days when days != [] <- round_days_left(build) do
      Map.update(ast, "state", %{key => days}, &Map.put(&1, key, days))
    else
      _ -> ast
    end
  end

  # ── the store ─────────────────────────────────────────────────────────────

  defp state(build_id) do
    case Store.get_raw(build_id, @store_key) do
      %{} = m -> m
      _ -> %{}
    end
  end

  defp remember(_build_id, added) when map_size(added) == 0, do: :ok

  defp remember(build_id, added) do
    s = state(build_id)
    Store.put_quiet(build_id, @store_key, Map.put(s, "inserted", Map.merge(Map.get(s, "inserted") || %{}, added)))
  end

  defp forget(_build_id, []), do: :ok

  defp forget(build_id, kinds) do
    s = state(build_id)
    Store.put_quiet(build_id, @store_key, Map.put(s, "inserted", Map.drop(Map.get(s, "inserted") || %{}, kinds)))
  end
end
