defmodule Autogenesis.GuestNames do
  @moduledoc """
  WHO SEES WHO DID IT — on the components where a guest's act could go either
  way (a question in a `QABox`, a sticker on a `StickerWall`), and on every
  LIST OF PEOPLE a page keeps: a sign-up sheet, a door list, who's bringing
  what, a date poll's voters, an availability grid's marks.

  THE HOST DECIDES, ON THE BLOCK. Every one of them takes a declared prop,
  `identity`:

      QABox        anonymous | hosts | everyone          (default hosts)
      StickerWall  hosts | everyone                      (default everyone)
      DatePoll, AvailabilityGrid, and a List / Table /
      Leaderboard showing a people list
                   guest_list | hosts | everyone         (default guest_list)

  It lives on the component because the component is optional: an event-wide
  setting for a block most events do not have would be noise. The host sets it
  from the block's edit sheet (`set_style`), the page-edit AI through an
  evolve; generated code never decides who sees a name, because this module
  enforces it at egress — the page only declares the level.

  (Until this, both were fixed: questions anonymous to everyone, the host
  included, and stickers attributed to the owner alone — not even a co-host.)

  ## A row keeps the promise it was made under

  The guest is told, at the moment they act, who will see their name. That
  promise is stamped on the row (`identity`) and a later change to the block
  can only make it STRICTER, never looser: the level in force for a row is
  the stricter of the row's stamp and the block's current setting. So a host
  switching an anonymous Q&A to "hosts" does not unmask anyone who already
  asked, and switching "everyone" to "hosts" takes names away from guests at
  once.

  Rows written before this had no stamp. They carry the promise they were
  made under: a question was anonymous, a sticker was the owner's to see
  (read as hosts – the hosting team the owner chose).

  PEOPLE LISTS ARE NOT STAMPED, on purpose. Their rows are the PAGE's shape —
  its table columns, its CSV headers, the blank record an "Add" builds from
  the first row — and the platform does not write into them. Their default
  level is also a moving one by nature: it follows the event's guest-list
  setting, which itself carries no promise (opening a closed guest list shows
  everyone who answered under it). So a people list reads the level in force
  now, and the guest-facing line says who decides rather than promising a
  level forever (`audiences/2`).

  ## What leaves the server

  For each row, per viewer: the `name` only when the level shows it to that
  viewer; `created_by` (an account or device id) only to a host who may see
  the name; and a `mine` flag always, so a guest can still find and withdraw
  their own. A guest never receives another guest's UNANSWERED question: only
  answered ones are public, and sending the rest for the app to hide was a
  privacy leak (PRODUCT-FLOW "Privacy that only holds on screen").

  ## People lists: which fields name a person

  The cut never guesses at English. A collection or `$state` array is a
  people list when the document itself says a field holds a person's name,
  in one of three ways (`people_fields/1`):

    1. A WRITE fills it from the caller. Any collection or array write whose
       value for a field is `$context.caller_name` (alone or inside a
       template) makes that field a NAME; `$context.caller_id` makes it an
       ID. A `$local` input the page prefills `"from": "caller_name"` counts
       as the caller's name when a write copies it into a row. `created_by`
       is always an ID — the platform stamps it on every collection row.
    2. A COMPONENT knows its own shape: an `AvailabilityGrid`'s
       `name_field` / `member_field` (default name / member). A `DatePoll`'s
       voters ride their own kind below.
    3. The page DECLARES it, for a name typed rather than stamped:
       `"schemas": {"signups": {"fields": {…}, "names": ["name"]}}` (a
       `"collections"` map or macro list is read the same way).

  A list with no name field is not a people list — ids alone name nobody.

  For a viewer the level does not admit, every row except their own loses
  its name fields, and its id fields are replaced with a stable stand-in
  (`anon-…`, per event). Not deleted: counts, "distinct people" and the
  grid's shading all key on the id, and a stand-in keeps them right while
  naming nobody. The viewer's OWN row is untouched, so `created_by ==
  $context.caller_id` still finds it; it also carries `mine`.

  ## Where the rows are, and date polls

  The cut follows the rows, not the collection's name: `egress/1` extends it
  to every query target, bound `data_source`, embedded join and derived key
  they are copied into. A `DatePoll`'s voters ride the same cut as kind
  `:date_poll` — who voted for which day is who is coming — at the poll's own
  `identity`, which follows the guest list unless the host says otherwise.
  """

  @qa_levels ~w(anonymous hosts everyone)
  @sticker_levels ~w(hosts everyone)
  @list_levels ~w(guest_list hosts everyone)
  @rank %{"anonymous" => 0, "hosts" => 1, "guest_list" => 2, "everyone" => 3}

  # The blocks a host may set `identity` on for a people list. DatePoll and
  # AvailabilityGrid always hold one; the other three only when what they show
  # is one (`block_root/2`).
  # PlaceVote (Sep 25 2026) holds one too: who put a place up and who voted.
  @people_blocks ~w(List Table Leaderboard DatePoll PlaceVote AvailabilityGrid)
  # What a people block's `identity` may say ("anonymous" reads as hosts).
  @list_identity ["anonymous" | @list_levels]

  def qa_levels, do: @qa_levels
  def sticker_levels, do: @sticker_levels
  def list_levels, do: @list_levels
  def people_blocks, do: @people_blocks

  @doc "Every value a `set_style` may write to `identity` (the union of the three)."
  def style_levels, do: ~w(anonymous guest_list hosts everyone)

  @doc "The level a block with no `identity` prop is at."
  def default(:qa), do: "hosts"
  def default(:sticker), do: "everyone"
  def default(:list), do: "guest_list"

  @doc "The level a block of this TYPE is at with no `identity` prop, or nil."
  def default_for_type("QABox"), do: default(:qa)
  def default_for_type("StickerWall"), do: default(:sticker)
  def default_for_type(type) when type in @people_blocks, do: default(:list)
  def default_for_type(_), do: nil

  @doc "The promise a row written before rows were stamped was made under."
  def legacy(:qa), do: "anonymous"
  def legacy(:sticker), do: "hosts"

  @doc "A block's declared level, read tolerantly (unknown reads as the default)."
  def normalize(:qa, v) when v in @qa_levels, do: v
  def normalize(:sticker, v) when v in @sticker_levels, do: v
  def normalize(:list, v) when v in @list_levels, do: v
  # A sticker wall has no anonymous setting; the nearest honest reading.
  def normalize(:sticker, "anonymous"), do: "hosts"
  # Neither has a guest-list setting; the nearest reading that shows no more.
  def normalize(:sticker, "guest_list"), do: "hosts"
  def normalize(:qa, "guest_list"), do: "hosts"
  # A people list always shows names to the hosts.
  def normalize(:list, "anonymous"), do: "hosts"
  def normalize(kind, _), do: default(kind)

  @doc "The promise stamped on a row, or the legacy one."
  def row_level(kind, %{} = row) do
    v = Map.get(row, "identity")
    if v in levels(kind), do: v, else: legacy(kind)
  end

  def row_level(kind, _), do: legacy(kind)

  defp levels(:qa), do: @qa_levels
  defp levels(:sticker), do: @sticker_levels

  @doc "The more private of two levels."
  def stricter(a, b), do: if(Map.fetch!(@rank, a) <= Map.fetch!(@rank, b), do: a, else: b)

  @doc "Does `level` show the name to this viewer?"
  def shows_name?("everyone", _host?), do: true
  def shows_name?("hosts", host?), do: host? == true
  def shows_name?(_, _), do: false

  @doc """
  Does a PEOPLE LIST (or a date poll) at `level` show names to this viewer?
  Hosts always see them; `guest_list` shows them to whoever the event's
  guest-list setting lets see who's coming (`list?`, cached on the viewer).
  """
  def names_visible?(_level, true = _host?, _list?), do: true
  def names_visible?("everyone", _host?, _list?), do: true
  def names_visible?("guest_list", _host?, list?), do: list? == true
  # The tuple a date poll carried before it had a level of its own.
  def names_visible?("list", _host?, list?), do: list? == true
  def names_visible?(_, _host?, _list?), do: false

  @doc """
  Every attributed collection on the page: `%{collection => {kind, level}}`.
  Two blocks on one collection hold it at the stricter of their levels.
  """
  def map(ast) when is_map(ast), do: collect(ast, %{})
  def map(_), do: %{}

  @doc "The level a new row in `collection` is written under, or nil if none."
  def level_for(ast, collection) do
    case Map.get(map(ast), collection) do
      {_kind, level} -> level
      _ -> nil
    end
  end

  defp collect(%{"type" => "QABox"} = node, acc) do
    coll = to_string(node["collection"] || Autogenesis.Questions.default_collection())
    collect_children(node, put_level(acc, coll, :qa, normalize(:qa, node["identity"])))
  end

  defp collect(%{"type" => "StickerWall"} = node, acc) do
    coll = to_string(node["collection"] || "stickers")
    collect_children(node, put_level(acc, coll, :sticker, normalize(:sticker, node["identity"])))
  end

  defp collect(node, acc) when is_map(node), do: collect_children(node, acc)
  defp collect(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect/2)
  defp collect(_, acc), do: acc

  defp collect_children(node, acc), do: Enum.reduce(node, acc, fn {_k, v}, a -> collect(v, a) end)

  defp put_level(acc, coll, kind, level) do
    Map.update(acc, coll, {kind, level}, fn {k, existing} -> {k, stricter(existing, level)} end)
  end

  # ── date poll voters ─────────────────────────────────────────────────────

  @doc """
  Every collection a `DatePoll` on this page writes into — the same walk as
  the channel's write allowlist (`BuildChannel.Writes.date_poll_collections/1`),
  here because core cannot call the web layer. Parity is pinned in
  `privacy_egress_test`.
  """
  def date_poll_collections(ast) when is_map(ast), do: ast |> collect_polls() |> Enum.uniq()
  def date_poll_collections(_), do: []

  defp collect_polls(%{"type" => "DatePoll"} = node),
    do: [to_string(node["collection"] || "date_votes") | collect_polls_children(node)]

  # THE PLACE VOTE (Sep 25 2026) rides the same cut as a date poll's: its rows
  # are the platform's, each keyed `<member>:…`, and who put a place up or
  # voted for one is a guest list.
  defp collect_polls(%{"type" => "PlaceVote"} = node),
    do: [to_string(node["collection"] || Autogenesis.PlaceVote.default_collection()) | collect_polls_children(node)]

  defp collect_polls(node) when is_map(node), do: collect_polls_children(node)
  defp collect_polls(list) when is_list(list), do: Enum.flat_map(list, &collect_polls/1)
  defp collect_polls(_), do: []

  defp collect_polls_children(node), do: Enum.flat_map(node, fn {_k, v} -> collect_polls(v) end)

  # ── people lists ─────────────────────────────────────────────────────────

  # Writes that put nothing new into a row: reads, removals, reorderings and
  # aggregates. Everything else named collection_* / array_* can.
  @non_writes ~w(collection_query collection_count collection_delete collection_clear
                 array_remove array_clear array_sort array_count array_sum array_avg
                 array_max array_min array_first array_last array_nth array_delta
                 array_shuffle array_rotate array_reorder array_move_item array_sum_product)

  # Keys of a write step that SELECT rows rather than fill them — a match on
  # `$context.caller_id` finds the caller's row and writes no field.
  @selecting_keys ~w(match where filter joins order_by)

  @doc """
  WHICH LISTS NAME PEOPLE: `%{root => %{names: [field], ids: [field]}}`, where
  a root is a collection name or a `$state` array key. See the moduledoc for
  the three sources. Q&A, sticker and date-poll collections are left to their
  own kinds; a list with no name field is left alone.
  """
  def people_fields(ast) when is_map(ast) do
    locals = caller_name_locals(ast)
    taken = MapSet.new(Map.keys(map(ast)) ++ date_poll_collections(ast))
    targets = query_targets(ast)

    ast
    |> collect_writes(locals, %{})
    |> add_declared(ast)
    |> add_grids(ast, targets)
    |> Enum.reduce(%{}, fn {root, %{names: names, ids: ids}}, acc ->
      names = names |> Enum.uniq() |> Enum.sort()

      if names == [] or MapSet.member?(taken, root) do
        acc
      else
        Map.put(acc, root, %{names: names, ids: Enum.sort(Enum.uniq(["created_by" | ids]) -- names)})
      end
    end)
  end

  def people_fields(_), do: %{}

  defp collect_writes(%{"type" => type} = node, locals, acc) when is_binary(type) do
    acc =
      with true <- write_step?(type),
           dest when is_binary(dest) <- write_dest(type, node) do
        Enum.reduce(written_fields(node, locals), acc, fn {field, kind}, a -> add_field(a, dest, field, kind) end)
      else
        _ -> acc
      end

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_writes(v, locals, a) end)
  end

  defp collect_writes(%{} = node, locals, acc),
    do: Enum.reduce(node, acc, fn {_k, v}, a -> collect_writes(v, locals, a) end)

  defp collect_writes(list, locals, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_writes(&1, locals, &2))

  defp collect_writes(_, _locals, acc), do: acc

  defp write_step?(type),
    do: (String.starts_with?(type, "collection_") or String.starts_with?(type, "array_")) and type not in @non_writes

  defp write_dest("collection_" <> _, node), do: trimmed(node["collection"])
  defp write_dest(_type, node), do: state_path(node["target"])

  defp trimmed(s) when is_binary(s) do
    case String.trim(s) do
      "" -> nil
      t -> t
    end
  end

  defp trimmed(_), do: nil

  # {field, :name | :id} for every field this step fills from the caller —
  # the value maps (value_source, updates, update_payload, …) and the
  # field/value pair of a set_field.
  defp written_fields(node, locals) do
    from_maps =
      for {key, %{} = values} <- node,
          key not in @selecting_keys,
          {field, value} <- values,
          is_binary(field),
          kind <- [value_kind(value, locals)],
          kind != nil,
          do: {field, kind}

    pair =
      case {node["field"], value_kind(node["value"] || node["to_value"], locals)} do
        {field, kind} when is_binary(field) and kind != nil -> [{field, kind}]
        _ -> []
      end

    from_maps ++ pair
  end

  defp value_kind(value, locals) when is_binary(value) do
    cond do
      String.contains?(value, "$context.caller_name") -> :name
      String.contains?(value, "$context.caller_id") -> :id
      MapSet.member?(locals, local_key(value)) -> :name
      true -> nil
    end
  end

  defp value_kind(_value, _locals), do: nil

  defp local_key(value) when is_binary(value) do
    case Regex.run(~r/^\$local\.([A-Za-z0-9_]+)$/, String.trim(value)) do
      [_, key] -> key
      _ -> nil
    end
  end

  defp local_key(_), do: nil

  defp add_field(acc, dest, field, kind) do
    entry = Map.get(acc, dest, %{names: [], ids: []})

    entry =
      case kind do
        :name -> %{entry | names: [field | entry.names]}
        :id -> %{entry | ids: [field | entry.ids]}
      end

    Map.put(acc, dest, entry)
  end

  # `$local` keys that hold the caller's own name: an input prefilled
  # `"from": "caller_name"`, or a local seeded with `$context.caller_name`.
  defp caller_name_locals(ast) do
    seeded =
      case ast["local"] do
        %{} = local ->
          for {k, v} <- local, is_binary(k), is_binary(v), String.contains?(v, "$context.caller_name"), do: k

        _ ->
          []
      end

    ast
    |> walk(MapSet.new(seeded), fn
      %{"from" => "caller_name", "bind" => bind}, acc when is_binary(bind) ->
        case local_key(bind) do
          nil -> acc
          key -> MapSet.put(acc, key)
        end

      _node, acc ->
        acc
    end)
  end

  defp add_declared(acc, ast) do
    ast
    |> declared_specs()
    |> Enum.reduce(acc, fn {coll, spec}, a ->
      spec |> declared_names() |> Enum.reduce(a, &add_field(&2, coll, &1, :name))
    end)
  end

  defp declared_specs(ast) do
    specs = fn
      %{} = m -> for {k, %{} = s} <- m, is_binary(k), do: {k, s}
      l when is_list(l) -> for %{"name" => k} = s <- l, is_binary(k), do: {k, s}
      _ -> []
    end

    specs.(ast["collections"]) ++ specs.(ast["schemas"])
  end

  @doc "The name fields a collection spec declares (`\"names\"`), tolerantly."
  def declared_names(%{"names" => names}) when is_list(names), do: Enum.filter(names, &(is_binary(&1) and &1 != ""))
  def declared_names(%{"names" => name}) when is_binary(name) and name != "", do: [name]
  def declared_names(_), do: []

  defp add_grids(acc, ast, targets) do
    ast
    |> walk([], fn
      %{"type" => "AvailabilityGrid"} = node, nodes -> [node | nodes]
      _node, nodes -> nodes
    end)
    |> Enum.reduce(acc, fn node, a ->
      case state_path(node["data_source"]) do
        nil ->
          a

        path ->
          root = Map.get(targets, path, path)

          a
          |> add_field(root, field_name(node["name_field"], "name"), :name)
          |> add_field(root, field_name(node["member_field"], "member"), :id)
      end
    end)
  end

  defp field_name(f, _default) when is_binary(f) and f != "", do: f
  defp field_name(_, default), do: default

  # target path → collection, for every collection_query on the page.
  defp query_targets(ast) do
    walk(ast, %{}, fn
      %{"type" => "collection_query", "collection" => c, "target" => t}, acc when is_binary(c) ->
        case state_path(t) do
          nil -> acc
          path -> Map.put_new(acc, path, String.trim(c))
        end

      _node, acc ->
        acc
    end)
  end

  defp walk(%{} = node, acc, fun), do: Enum.reduce(node, fun.(node, acc), fn {_k, v}, a -> walk(v, a, fun) end)
  defp walk(list, acc, fun) when is_list(list), do: Enum.reduce(list, acc, &walk(&1, &2, fun))
  defp walk(_other, acc, _fun), do: acc

  @doc """
  EVERY STATE PATH THE CUT MUST REACH: `%{path => {kind, level}}` (a people
  list is `{:people, level, fields}`).

  `map/1` answers "which collections are attributed" and stays keyed by
  collection, because the write paths and the desk ask exactly that. But the
  rows do not only live at `state[<collection>]`. A `collection_query` may load
  them into any target, a block's `data_source` may read them from anywhere,
  and a derived key may copy them one hop further — and the old cut, which
  looked only under the collection's own name, let a guest read every pending
  question through `"target": "qa_rows"` while the box showed them nothing.

  So the rule travels the way `StateProjection.expand_row_scopes/2` makes a
  row scope travel: to every query target and bound `data_source` naming the
  collection, into every row a join embeds it in (path `"<target>><as>"`),
  then to every derived key transitively sourced from any of those. Computed
  once per socket, like the scope config.

  DATE POLLS ride the same map as kind `:date_poll`, and PEOPLE LISTS as
  `:people`, both at the level their blocks declare (`guest_list` when none
  does): the stricter of every people block reading that list.
  """
  def egress(ast) when is_map(ast) do
    {roots, paths} = roots_and_paths(ast)
    Map.new(paths, fn {path, root} -> {path, Map.fetch!(roots, root)} end)
  rescue
    _ -> map(ast)
  end

  def egress(_), do: %{}

  # {root => entry, path => root}. Roots come first and win over aliases.
  defp roots_and_paths(ast) do
    roots =
      ast
      |> date_poll_collections()
      |> Map.new(&{&1, {:date_poll, default(:list)}})
      |> Map.merge(Map.new(people_fields(ast), fn {root, f} -> {root, {:people, default(:list), Map.put(f, :root, root)}} end))
      |> Map.merge(map(ast))

    if roots == %{} do
      {%{}, %{}}
    else
      keys = Map.keys(roots)

      paths =
        ast
        |> collect_aliases(keys, [])
        |> Enum.reduce(Map.new(keys, &{&1, &1}), fn {path, root}, acc -> Map.put_new(acc, path, root) end)

      paths =
        ast
        |> Autogenesis.StateProjection.derived_dependents(Map.keys(paths))
        |> Enum.reduce(paths, fn {dname, src}, acc -> Map.put_new(acc, dname, Map.fetch!(paths, src)) end)

      {apply_block_levels(roots, ast, paths), paths}
    end
  end

  # The level each people list and date poll is held at: the stricter of the
  # `identity` every people block reading it declares. A block that declares
  # nothing has no opinion, so one "everyone" is not undone by a Leaderboard
  # on the same list that never said anything.
  defp apply_block_levels(roots, ast, paths) do
    declared =
      walk(ast, %{}, fn
        %{"type" => type, "identity" => level} = node, acc
        when type in @people_blocks and is_binary(level) and level in @list_identity ->
          case block_root_in(node, paths) do
            nil -> acc
            root -> Map.update(acc, root, normalize(:list, level), &stricter(&1, normalize(:list, level)))
          end

        _node, acc ->
          acc
      end)

    Enum.reduce(declared, roots, fn {root, level}, acc ->
      case Map.get(acc, root) do
        {:people, _, fields} -> Map.put(acc, root, {:people, level, fields})
        {:date_poll, _} -> Map.put(acc, root, {:date_poll, level})
        _ -> acc
      end
    end)
  end

  @doc """
  The people list (or date poll) a block shows — its root collection or state
  key — or nil when it shows none. The host's control reads this to decide
  whether the block gets a "Who sees names" choice.
  """
  def block_root(ast, %{} = node) when is_map(ast) do
    {roots, paths} = roots_and_paths(ast)

    case block_root_in(node, paths) do
      nil ->
        nil

      root ->
        case Map.get(roots, root) do
          {:people, _, _} -> root
          {:date_poll, _} -> root
          _ -> nil
        end
    end
  rescue
    _ -> nil
  end

  def block_root(_, _), do: nil

  defp block_root_in(node, paths) do
    [node_collection(node), bound_key(node["data_source"]), bound_key(node["source"])]
    |> Enum.find_value(fn
      key when is_binary(key) ->
        Map.get(paths, key) || Map.get(paths, key |> String.split(".") |> hd())

      _ ->
        nil
    end)
  end

  # The state key an expression reads first — `$state.signups | …` shows the
  # signups list whatever the pipe does after.
  defp bound_key(p) when is_binary(p) do
    p = p |> String.trim() |> String.replace_prefix("$state.", "")

    case Regex.run(~r/^[A-Za-z_][A-Za-z0-9_.]*/, p) do
      [key] -> String.trim_trailing(key, ".")
      _ -> nil
    end
  end

  defp bound_key(_), do: nil

  @attributed_types ~w(QABox StickerWall DatePoll PlaceVote List Table Leaderboard AvailabilityGrid)

  # {path, collection} for every query target and bound data_source of an
  # attributed collection. Walks the whole document (forks included), and
  # inline action steps as well as the named `actions` map.
  defp collect_aliases(%{} = node, colls, acc) do
    acc =
      case node do
        %{"type" => "collection_query", "collection" => c, "target" => t} when is_binary(c) ->
          acc
          |> add_alias(state_path(t), String.trim(c), colls)
          |> add_join_aliases(state_path(t), node["joins"], colls)

        %{"type" => type, "data_source" => ds} when type in @attributed_types ->
          add_alias(acc, state_path(ds), node_collection(node), colls)

        _ ->
          acc
      end

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_aliases(v, colls, a) end)
  end

  defp collect_aliases(list, colls, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_aliases(&1, colls, &2))

  defp collect_aliases(_, _colls, acc), do: acc

  defp add_alias(acc, path, coll, colls) when is_binary(path) and is_binary(coll) do
    if coll in colls and path != coll, do: [{path, coll} | acc], else: acc
  end

  defp add_alias(acc, _path, _coll, _colls), do: acc

  # A join embeds a cut list's rows INSIDE another list's rows (`row[as]`),
  # so the cut has to follow it there: path "<target>><as>".
  defp add_join_aliases(acc, base, joins, colls) when is_binary(base) and is_list(joins) do
    Enum.reduce(joins, acc, fn
      %{"collection" => c, "as" => as}, a when is_binary(c) and is_binary(as) and as != "" ->
        if String.trim(c) in colls, do: [{base <> ">" <> as, String.trim(c)} | a], else: a

      _join, a ->
        a
    end)
  end

  defp add_join_aliases(acc, _base, _joins, _colls), do: acc

  defp node_collection(%{"type" => "QABox"} = n), do: to_string(n["collection"] || Autogenesis.Questions.default_collection())
  defp node_collection(%{"type" => "StickerWall"} = n), do: to_string(n["collection"] || "stickers")
  defp node_collection(%{"type" => "DatePoll"} = n), do: to_string(n["collection"] || "date_votes")
  defp node_collection(%{"type" => "PlaceVote"} = n), do: to_string(n["collection"] || Autogenesis.PlaceVote.default_collection())

  defp node_collection(%{"type" => type, "collection" => c}) when type in @people_blocks and is_binary(c),
    do: trimmed(c)

  defp node_collection(_), do: nil

  # A bare or `$state.`-prefixed key path; anything else ($local, a pipe, a
  # template string) is not server state and has nothing to cut.
  defp state_path(p) when is_binary(p) do
    p = p |> String.trim() |> String.replace_prefix("$state.", "")

    cond do
      p == "" -> nil
      String.starts_with?(p, "$") -> nil
      String.contains?(p, ["{", "|", " ", "["]) -> nil
      true -> p
    end
  end

  defp state_path(_), do: nil

  @doc "Is this scope viewer on the hosting team?"
  def host_viewer?(%{} = viewer),
    do: Map.get(viewer, :owner?) == true or "host" in (Map.get(viewer, :roles) || [])

  def host_viewer?(_), do: false

  @doc "Scrub a state map's attributed collections for one viewer."
  def scrub_state(state, attribution, viewer)
      when is_map(state) and is_map(attribution) and map_size(attribution) > 0 do
    host? = host_viewer?(viewer)
    cid = to_string(Map.get(viewer || %{}, :caller_id) || "")
    list? = host? or list_viewer?(viewer)

    Enum.reduce(attribution, state, fn
      {path, {:date_poll, level}}, acc ->
        update_rows(acc, path, &scrub_votes(&1, names_visible?(level, host?, list?), cid))

      {path, {:people, level, fields}}, acc ->
        if names_visible?(level, host?, list?),
          do: acc,
          else: update_rows(acc, path, &scrub_people(&1, fields, cid, pseudonym_key(viewer)))

      {path, {kind, current}}, acc ->
        update_rows(acc, path, &scrub_rows(kind, current, &1, host?, cid))
    end)
  end

  def scrub_state(state, _attribution, _viewer), do: state

  @doc """
  May this viewer see who is coming? Read off the viewer map, where
  `BuildChannel.Writes.scope_viewer/3` put `GuestPrivacy.list_allowed?/2` at
  join (refreshed on `rsvp_changed` / `details_changed`), so the cut stays a
  DB-free transform. Absent reads as NO — fail closed.
  """
  def list_viewer?(%{} = viewer), do: Map.get(viewer, :list_allowed?) == true
  def list_viewer?(_), do: false

  # A dotted path walks maps; a list in the middle is not a path we cut, and
  # a key that is not a list is left alone. "<path>><field>" is a join's
  # embed: the rows at <path> each carry the cut rows under <field>, one
  # (belongs_to) or a list (has_many).
  defp update_rows(state, path, fun) when is_map(state) do
    case String.split(path, ">", parts: 2) do
      [base, field] ->
        update_rows(state, base, fn rows -> Enum.map(rows, &update_embed(&1, field, fun)) end)

      [_] ->
        case String.split(path, ".", parts: 2) do
          [key] ->
            case Map.get(state, key) do
              rows when is_list(rows) -> Map.put(state, key, fun.(rows))
              _ -> state
            end

          [key, rest] ->
            case Map.get(state, key) do
              %{} = sub -> Map.put(state, key, update_rows(sub, rest, fun))
              _ -> state
            end
        end
    end
  end

  defp update_rows(state, _path, _fun), do: state

  defp update_embed(%{} = row, field, fun) do
    case Map.get(row, field) do
      list when is_list(list) ->
        Map.put(row, field, fun.(list))

      %{} = one ->
        case fun.([one]) do
          [kept] -> Map.put(row, field, kept)
          _ -> Map.put(row, field, nil)
        end

      _ ->
        row
    end
  end

  defp update_embed(row, _field, _fun), do: row

  # WHO VOTED FOR WHICH DAY is a guest list. A viewer the list gate admits
  # (and every host) keeps the rows as written; anyone else keeps the `date`
  # — so every count is still right — and loses who. `mine` rides on every
  # row for everyone, so the app never needs another person's id to find its
  # own vote. The viewer's OWN row keeps `voter_key` (it is their id), which
  # is what lets an app from before `mine` still highlight their vote.
  defp scrub_votes(rows, true = _list?, cid),
    do: Enum.map(rows, fn r -> if is_map(r), do: Map.put(r, "mine", vote_mine?(r, cid)), else: r end)

  defp scrub_votes(rows, false, cid) do
    Enum.map(rows, fn
      %{} = r ->
        mine = vote_mine?(r, cid)

        r
        |> Map.drop(["name", "created_by"])
        |> then(&if(mine, do: &1, else: Map.delete(&1, "voter_key")))
        |> Map.put("mine", mine)

      other ->
        other
    end)
  end

  # A date poll's key is `<member>:<date>`; a place vote's `<member>:vote` or
  # `<member>:suggest:<place>` (Sep 25 2026) – every one of them `<member>:`
  # first, which is what is read.
  defp vote_mine?(%{} = row, cid) do
    cid != "" and
      (to_string(Map.get(row, "created_by") || "") == cid or
         to_string(Map.get(row, "voter_key") || "") == "#{cid}:#{Map.get(row, "date")}" or
         String.starts_with?(to_string(Map.get(row, "voter_key") || ""), cid <> ":"))
  end

  # A PEOPLE LIST for a viewer the level does not admit: their own row as it
  # is (plus `mine`), everyone else's without a name and with a stand-in for
  # each id. `mine` never overwrites a field the page itself keeps.
  defp scrub_people(rows, %{names: names, ids: ids}, cid, key) do
    Enum.map(rows, fn
      %{} = row ->
        if own_row?(row, ids, cid) do
          Map.put_new(row, "mine", true)
        else
          row
          |> Map.drop(names)
          |> stand_in_ids(ids, key)
          |> Map.put_new("mine", false)
        end

      other ->
        other
    end)
  end

  defp own_row?(row, ids, cid) do
    cid != "" and
      Enum.any?(ids, fn f ->
        case Map.get(row, f) do
          v when is_binary(v) or is_integer(v) -> to_string(v) == cid
          _ -> false
        end
      end)
  end

  defp stand_in_ids(row, ids, key) do
    Enum.reduce(ids, row, fn f, r ->
      case Map.get(r, f) do
        nil -> r
        "" -> r
        v when is_binary(v) or is_integer(v) -> Map.put(r, f, stand_in(v, key))
        # Anything else in an id field is not an id we can stand in for.
        _ -> Map.delete(r, f)
      end
    end)
  end

  # Stable per event, so "distinct people", a grid's shading and a match
  # between two cut lists still hold — and meaningless outside it.
  defp stand_in(value, key) do
    digest = :crypto.mac(:hmac, :sha256, key, to_string(value)) |> Base.url_encode64(padding: false)
    "anon-" <> binary_part(digest, 0, 12)
  end

  defp pseudonym_key(viewer) do
    base =
      case Application.get_env(:autogenesis, AutogenesisWeb.Endpoint) do
        conf when is_list(conf) -> Keyword.get(conf, :secret_key_base)
        _ -> nil
      end

    "#{base || "autogenesis-guest-names"}:#{Map.get(viewer || %{}, :build_id)}"
  end

  @doc """
  What the cut takes away from this viewer, for telemetry — read once per
  join, never per push. `base` is `map/1`'s key set, so a Q&A row dropped
  anywhere else counts as filtered through an alternate target.

  `people_rows` counts other people's rows whose names were cut, once per
  list (the fullest copy of it in state); `people_lists` how many lists lost
  any; `people_levels` / `date_poll_levels` the levels in force where they did.
  """
  def redaction_report(state, attribution, viewer, base_keys \\ [])

  def redaction_report(state, attribution, viewer, base_keys)
      when is_map(state) and is_map(attribution) do
    host? = host_viewer?(viewer)
    cid = to_string(Map.get(viewer || %{}, :caller_id) || "")
    list? = host? or list_viewer?(viewer)

    acc =
      Enum.reduce(attribution, Map.put(empty_report(), :people, %{}), fn
        {path, {:date_poll, level}}, acc ->
          if names_visible?(level, host?, list?) do
            acc
          else
            hidden = path |> rows_at(state) |> Enum.count(&(is_map(&1) and not vote_mine?(&1, cid)))
            acc = Map.update!(acc, :date_poll_rows, &(&1 + hidden))

            if hidden > 0,
              do: Map.put(acc, :date_poll_levels, Enum.uniq([level | acc.date_poll_levels])),
              else: acc
          end

        {path, {:people, level, %{root: root, ids: ids}}}, acc ->
          if names_visible?(level, host?, list?) do
            acc
          else
            hidden = path |> rows_at(state) |> Enum.count(&(is_map(&1) and not own_row?(&1, ids, cid)))

            Map.update!(acc, :people, fn m ->
              Map.update(m, root, {hidden, level}, fn {n, l} -> {max(n, hidden), l} end)
            end)
          end

        {path, {:qa, _}}, acc when not host? ->
          if path in base_keys do
            acc
          else
            rows = rows_at(path, state)
            kept = Enum.count(rows, &public_row?(:qa, &1, false, cid))
            Map.update!(acc, :qa_alias_rows, &(&1 + length(rows) - kept))
          end

        _, acc ->
          acc
      end)

    cut = for {_root, {n, level}} <- acc.people, n > 0, do: {n, level}

    acc
    |> Map.delete(:people)
    |> Map.put(:people_rows, cut |> Enum.map(&elem(&1, 0)) |> Enum.sum())
    |> Map.put(:people_lists, length(cut))
    |> Map.put(:people_levels, cut |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> Enum.sort())
    |> Map.update!(:date_poll_levels, &Enum.sort/1)
  rescue
    _ -> empty_report()
  end

  def redaction_report(_state, _attribution, _viewer, _base), do: empty_report()

  defp empty_report,
    do: %{date_poll_rows: 0, date_poll_levels: [], qa_alias_rows: 0, people_rows: 0, people_lists: 0, people_levels: []}

  defp rows_at(path, state) do
    if String.contains?(path, ">") do
      []
    else
      case get_in(state, String.split(path, ".")) do
        rows when is_list(rows) -> rows
        _ -> []
      end
    end
  rescue
    _ -> []
  end

  @doc "The same, over a full_state payload (`%{state: …}`)."
  def scrub_full_state(%{state: st} = payload, attribution, viewer) when is_map(st),
    do: Map.put(payload, :state, scrub_state(st, attribution, viewer))

  def scrub_full_state(payload, _attribution, _viewer), do: payload

  defp scrub_rows(kind, current, rows, host?, cid) do
    rows
    |> Enum.filter(&public_row?(kind, &1, host?, cid))
    |> Enum.map(&scrub_row(kind, current, &1, host?, cid))
  end

  # A guest sees answered questions and their own; hosts see the queue.
  defp public_row?(:qa, %{} = row, false, cid),
    do: Autogenesis.Questions.answered?(row) or mine?(row, cid)

  defp public_row?(_kind, _row, _host?, _cid), do: true

  defp scrub_row(kind, current, %{} = row, host?, cid) do
    shown? = shows_name?(stricter(current, row_level(kind, row)), host?)

    row
    |> then(&if(shown?, do: &1, else: Map.delete(&1, "name")))
    |> then(&if(shown? and host?, do: &1, else: Map.delete(&1, "created_by")))
    |> Map.put("mine", mine?(row, cid))
  end

  defp scrub_row(_kind, _current, other, _host?, _cid), do: other

  defp mine?(%{} = row, cid), do: cid != "" and to_string(Map.get(row, "created_by")) == cid
  defp mine?(_, _), do: false

  # ── what the guest is told, and what the host changed ────────────────────

  @doc """
  WHO WILL SEE A NAME, in the words the app shows — per list path and per
  named action that writes a name into one. `list_level` is the event's
  guest-list setting (`GuestPrivacy.list_level/1`). Each audience is one of
  `everyone | answered | approved | hosts`; `"guest_list"` is what the event's
  own list resolves to, so the app can stay quiet where a list says nothing
  the guest list does not already.
  """
  def audiences(ast, list_level) when is_map(ast) do
    guest_list = list_audience(list_level)
    {roots, paths} = roots_and_paths(ast)

    audience = fn
      {:people, level, _} -> level_audience(level, guest_list)
      {:date_poll, level} -> level_audience(level, guest_list)
      _ -> nil
    end

    lists =
      for {path, root} <- paths,
          not String.contains?(path, ">"),
          a <- [audience.(Map.get(roots, root))],
          a != nil,
          into: %{},
          do: {path, a}

    locals = caller_name_locals(ast)

    actions =
      case ast["actions"] do
        %{} = named ->
          for {id, body} <- named,
              is_binary(id),
              a <- [action_audience(body, locals, roots, paths, audience)],
              a != nil,
              into: %{},
              do: {id, a}

        _ ->
          %{}
      end

    %{"guest_list" => guest_list, "lists" => lists, "actions" => actions}
  rescue
    _ -> %{"guest_list" => "everyone", "lists" => %{}, "actions" => %{}}
  end

  def audiences(_, _), do: %{"guest_list" => "everyone", "lists" => %{}, "actions" => %{}}

  @audience_rank %{"hosts" => 0, "approved" => 1, "answered" => 2, "everyone" => 3}

  # The widest audience any name this action writes will reach — the honest
  # thing to tell someone about to tap it.
  defp action_audience(body, locals, roots, paths, audience) do
    body
    |> collect_writes(locals, %{})
    |> Enum.flat_map(fn {dest, %{names: names}} ->
      with [_ | _] <- names,
           root when is_binary(root) <- Map.get(paths, dest),
           {:people, _, %{names: list_names}} = entry <- Map.get(roots, root),
           true <- Enum.any?(names, &(&1 in list_names)) do
        [audience.(entry)]
      else
        _ -> []
      end
    end)
    |> case do
      [] -> nil
      found -> Enum.max_by(found, &Map.fetch!(@audience_rank, &1))
    end
  end

  defp list_audience("hosts"), do: "hosts"
  defp list_audience("rsvp"), do: "answered"
  defp list_audience("approval"), do: "approved"
  defp list_audience(_), do: "everyone"

  defp level_audience("everyone", _guest_list), do: "everyone"
  defp level_audience("hosts", _guest_list), do: "hosts"
  defp level_audience(_guest_list_level, guest_list), do: guest_list

  @doc """
  What a host's `identity` change on the block at `path` was, for telemetry:
  `%{"component", "from", "to", "collection"}` (`from`/`to` are the levels in
  force — the component's default when the prop is absent; `collection` is
  the list the block shows, "" when it shows none).
  """
  def identity_change(before_ast, after_ast, path) when is_list(path) do
    before = node_at(before_ast, path)
    now = node_at(after_ast, path) || before
    type = to_string((now || %{})["type"] || "")
    default = default_for_type(type) || ""

    collection =
      if is_map(now) and type in @people_blocks, do: block_root(after_ast, now)

    level = fn node ->
      case (node || %{})["identity"] do
        v when is_binary(v) and v != "" -> v
        _ -> default
      end
    end

    %{
      "component" => type,
      "from" => level.(before),
      "to" => level.(now),
      "collection" => to_string(collection || "")
    }
  end

  defp node_at(ast, path) do
    Enum.reduce_while(path, ast, fn
      key, %{} = m when is_binary(key) -> {:cont, Map.get(m, key)}
      idx, l when is_list(l) and is_integer(idx) and idx >= 0 -> {:cont, Enum.at(l, idx)}
      _, _ -> {:halt, nil}
    end)
    |> case do
      %{} = node -> node
      _ -> nil
    end
  end
end
