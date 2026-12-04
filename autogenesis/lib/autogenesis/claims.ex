defmodule Autogenesis.Claims do
  @moduledoc """
  SKELETON §1 (the bring list, Sep 2026): the declared claim pointer, and
  the platform's read of it.

  THE PROBLEM. The bring list is the central event mechanic after the RSVP,
  and it was the one with no declaration — so three consumers guessed at it,
  and all three guesses were wrong somewhere:

    * `EventBrief.unclaimed/1` sniffed every list in state for a field from a
      ten-word `@holder_fields` list. Potluck's `dishes` rows carry `name`,
      which is not in it, so the flagship potluck was invisible to the brief.
      Gift-exchange's `wishes` carry `owner_name`, which IS in it, so an
      entirely unclaimed wishlist reported zero unclaimed.
    * `Watchers.coverage/3` matched diet words against whatever those rows
      happened to hold.
    * `Shape.has_claim_list?/1` was `String.contains?` for "unique_by" over
      the encoded actions — and no template actually claims that way, so the
      "add a bring list" card was proposed to potluck.

  THE CONTRACT. A page declares a top-level `"claims"` pointer – one map, or
  a LIST of them for a page with several lists (shifts AND a bring list;
  DAYS-AND-SLOTS-PLAN §B7, the way `poll` became a list). There are two claim
  shapes in the wild and each pointer carries exactly one:

  ONE-PER-ROW — the holder is a field on the row itself:

      "claims": {"source": "jobs", "item": "title", "holder": "claimed_by",
                 "category": "room"}

  QUOTA — the row carries a count and the fills live in a SECOND list keyed
  back to it (potluck's courses/dishes, carpool's pickups/seat_claims):

      "claims": {"source": "courses", "item": "label", "needed": "needed",
                 "category": "kind",
                 "via": {"source": "dishes", "key": "course_id", "who": "name"}}

    * `source`   a bare state key (a seeded list, a derived key) or a
                 collection name — never a `$state.` binding;
    * `item`     the row field holding the label — default "item";
    * `holder`   the row field naming who claimed it (one-per-row);
    * `via`      the fills list: its `source`, the `key` pointing back at the
                 row, the field naming `who`, an optional `who_key` (below)
                 and an optional `match` naming the row's own key field —
                 default "id" – and an optional `qty`, the fill's field
                 holding how many it covers ("two nets of firewood"; WALK-LOG
                 Journey 31: a claim for 2 counted as 1) – default 1 each;
    * `needed`   optional count field — default 1 per row;
    * `category` optional grouping field (main / side / dessert, room,
                 station) so coverage can reason by kind;
    * `at`       optional (DAYS-AND-SLOTS-PLAN §B6): the ITEM row's field
                 holding when it happens – the agenda's grammar (ISO datetime,
                 ISO date, or a UTC instant). A shift, a slot, a seating. With
                 it the reminders say the time, a passed item stops being
                 "still open", and each person hears before their own time;
    * `holder_key` / `via.who_key`  optional: the field on the SAME row that
                 stores who claimed it as an IDENTITY rather than a display
                 name — almost every generated claim action already writes
                 `$context.caller_id` into one ("claimed_by" next to
                 "claimed_by_name", "user_id" next to "name"). Declaring it is
                 what lets the platform address that person.

  IDENTITY (GOOD-CASE §0). `holders` are names; `people` are the same names
  WITH a member key where the platform actually has one. A key comes from
  exactly two places and is never inferred: the reserved `"member_key"` a row
  was stamped with (`claim_assign` writes it when a host seats somebody), and
  the field the pointer DECLARES as the identity field. Matching a holder's
  name back to the roster is forbidden — it is the guess this platform
  refuses everywhere else, and it is wrong the first time two guests are both
  called Sam. A row with no key is still perfectly usable by anything that
  names people in text; it is only a per-person message that needs one.

  A CLAIM IS A COMMITMENT (DAYS-AND-SLOTS-PLAN §B): who took what, and
  optionally when. So an appointment board is a claim list too, with no
  pointer: a `SlotBoard` names its own rows (`data_source`), its label, who
  booked (`who_key`, an identity) and when (`at_key`), and `specs/1` reads
  every board beside the declared pointers – booked when its `available`
  field is false. One reader, so the desk, the reminders and the release on a
  "no" treat a booked slot exactly like a claimed dish.

  `ClaimsValidator` checks the shape at build time. The platform never writes
  to the pointer; it only READS through it:

    * `items/1`   every claim row with its fill state;
    * `open/1`    the rows still short — the brief's "N still unclaimed",
                  the unclaimed blast draft, the d1 push line;
    * `by_category/1`  coverage's read (a vegetarian coming and nothing
                  claimed in category "main" tagged vegetarian).

  `text` on each item is the row's full string content — for the quota shape,
  the fills' text too. `Watchers.coverage/3` matches diet synonyms against it,
  because on a potluck the diet word lives in `dishes.dietary`, not in the
  course label. A read that exposed only `item` would regress the one thing
  coverage exists for.

  `taken_text` is the narrower half: only what has actually been claimed or
  brought. It is what makes coverage worth sharpening — "is a vegetarian dish
  ON the list" and "has anyone actually BROUGHT one" are different questions,
  and an empty slot labelled "veggie main" answered the first one yes.

  Everything here is pure except `items/1`'s reads (the synced state blob,
  and the collection when the state key is empty).
  """

  alias Autogenesis.{Collections, Needs, Sandbox}

  @type item :: %{
          item: String.t(),
          text: String.t(),
          taken_text: String.t(),
          category: String.t() | nil,
          needed: pos_integer,
          have: non_neg_integer,
          claimed?: boolean,
          diet: [String.t()],
          holders: [String.t()],
          people: [%{name: String.t(), key: String.t() | nil}]
        }

  @doc """
  Every list this page's people take things from: the declared pointers (a
  map, or a list of maps) and then every appointment board no pointer already
  names. `[]` when there are none.
  """
  def specs(ast) when is_map(ast) do
    declared = declared_specs(ast)
    named = MapSet.new(declared, & &1.source)
    declared ++ Enum.reject(board_specs(ast), &MapSet.member?(named, &1.source))
  rescue
    _ -> []
  end

  def specs(_), do: []

  @doc "The declared pointers only, in order (a map is a list of one)."
  def declared_specs(%{"claims" => %{} = c}), do: [spec_of(c)] |> Enum.reject(&is_nil/1)

  def declared_specs(%{"claims" => list}) when is_list(list),
    do: list |> Enum.filter(&is_map/1) |> Enum.map(&spec_of/1) |> Enum.reject(&is_nil/1)

  def declared_specs(_), do: []

  @doc """
  The FIRST declared pointer, or nil – for the few callers that act on one
  list (a copy pass names one). Everything that reads what people took on
  reads `specs/1`.
  """
  def spec(ast) when is_map(ast), do: ast |> declared_specs() |> List.first()
  def spec(_), do: nil

  @doc "The list (declared or a board) whose items live in `source`, or nil."
  def spec_for(ast, source) when is_binary(source), do: ast |> specs() |> Enum.find(&(&1.source == source))
  def spec_for(_, _), do: nil

  # ── appointment boards (DAYS-AND-SLOTS-PLAN §B8) ──────────────────────────

  @doc """
  Every `SlotBoard` on the page as a one-per-row list: its rows, its label
  (`label_key`), who booked it (the first `booked_fields` entry, else
  "name"), WHO as an identity (`who_key`), when (`at_key`), and booked while
  `available_key` is false. A board without a readable `data_source` is
  skipped.
  """
  def board_specs(ast) when is_map(ast) do
    ast
    |> Autogenesis.AstRoots.roots()
    |> collect_boards()
    |> Enum.flat_map(fn node ->
      case board_source(node["data_source"]) do
        nil ->
          []

        source ->
          name =
            case node["booked_fields"] do
              [f | _] when is_binary(f) and f != "" -> f
              _ -> "name"
            end

          [
            %{
              source: source,
              item: field(node["label_key"], "label"),
              needed: nil,
              category: nil,
              holder: name,
              holder_key: str(node["who_key"]),
              diet: nil,
              via: nil,
              # "at" by default: the host's slot editor writes it there.
              at: field(node["at_key"], "at"),
              available: field(node["available_key"], "available"),
              # MANUAL-LIFECYCLE-AUDIT F31: the host's per-person limit, or
              # nil for none (the default).
              per_person: per_person(node["per_person"]),
              # Only people who said Going may book (the host's option).
              going_only: node["going_only"] == true,
              board: true
            }
          ]
      end
    end)
    |> Enum.uniq_by(& &1.source)
  end

  def board_specs(_), do: []

  defp per_person(n) when is_integer(n) and n > 0, do: n
  defp per_person(_), do: nil

  defp collect_boards(%{"type" => "SlotBoard"} = node),
    do: [node | Enum.flat_map(node, fn {_k, v} -> collect_boards(v) end)]

  defp collect_boards(%{} = m), do: Enum.flat_map(m, fn {_k, v} -> collect_boards(v) end)
  defp collect_boards(l) when is_list(l), do: Enum.flat_map(l, &collect_boards/1)
  defp collect_boards(_), do: []

  defp board_source("$state." <> rest), do: rest |> String.split(".") |> hd() |> str()
  defp board_source(s) when is_binary(s), do: if(String.contains?(s, "$"), do: nil, else: str(s))
  defp board_source(_), do: nil

  defp spec_of(%{"source" => source} = c) when is_binary(source) and source != "" do
    holder = str(c["holder"])
    via = via_spec(c["via"])

    # Exactly one of holder / via. Both declared is malformed — the validator
    # reports it; here holder wins so the page still reads rather than going
    # silent on a build that already shipped.
    if is_nil(holder) and is_nil(via) do
      nil
    else
      %{
        source: source,
        item: field(c["item"], "item"),
        needed: str(c["needed"]),
        category: str(c["category"]),
        holder: holder,
        # The identity field beside the holder. Meaningless without a holder,
        # so it is dropped with the shape it belongs to.
        holder_key: holder && str(c["holder_key"]),
        # DOCTRINE-AUDIT §10a. The field on the CLAIMED thing holding its dish
        # tags. On a quota list the claimed thing is the FILL (potluck's dish),
        # so the canonical spelling is "via.diet"; on a one-per-row list it is
        # the row itself. Read tolerantly from either place -- a pointer is a
        # hint the platform reads, and refusing a model's near-miss spelling
        # would cost the read for no gain.
        diet: str((via && via[:diet]) || c["diet"]),
        via: if(holder, do: nil, else: via),
        # DAYS-AND-SLOTS-PLAN §B6: when each item happens, on the ITEM row.
        at: str(c["at"])
      }
    end
  end

  defp spec_of(_), do: nil

  defp via_spec(%{"source" => s, "key" => k, "who" => w} = v)
       when is_binary(s) and s != "" and is_binary(k) and k != "" and is_binary(w) and w != "" do
    %{
      source: s,
      key: k,
      who: w,
      who_key: str(v["who_key"]),
      diet: str(v["diet"]),
      match: field(v["match"], "id"),
      qty: str(v["qty"])
    }
  end

  defp via_spec(_), do: nil

  @doc "True when the page declares a pointer (not only a board)."
  def declared?(ast), do: declared_specs(ast) != []

  defp field(v, _default) when is_binary(v) and v != "", do: v
  defp field(_, default), do: default

  defp str(v) when is_binary(v) do
    case String.trim(v) do
      "" -> nil
      s -> s
    end
  end

  defp str(_), do: nil

  @doc """
  Every claim row for a build, with how many of it are needed and how many
  are in. `[]` when the page declares no claims or the list is empty.
  """
  def items(%Sandbox.Build{} = build) do
    ast = decode(build.raw_code)
    state = Sandbox.Store.get_raw(build.id, "app_state", nil) || Map.get(ast, "state", %{})
    items_from(ast, state, build.id)
  rescue
    _ -> []
  end

  def items(build_id) when is_integer(build_id), do: items(Sandbox.get_build!(build_id))
  def items(_), do: []

  @doc """
  The same read for a caller that already holds the AST and the synced state
  — `EventBrief.assemble/7` does, and re-reading the store there would be a
  second trip for rows it is already sitting on.
  """
  def items_from(ast, state, build_id) do
    offset = if is_integer(build_id), do: Autogenesis.Agenda.owner_offset(build_id), else: 0
    now = NaiveDateTime.add(NaiveDateTime.utc_now(), offset * 60, :second)
    names = list_names(ast, state)

    ast
    |> specs()
    |> Enum.flat_map(fn spec ->
      rows = rows_for(build_id, ast, state, spec.source)
      fills = if spec.via, do: rows_for(build_id, ast, state, spec.via.source), else: []

      rows
      |> parse_items(fills, spec, offset)
      |> Enum.map(&(&1 |> put_past(now) |> Map.put(:list_name, Map.get(names, spec.source))))
    end)
  rescue
    _ -> []
  end

  @doc """
  WHO HOLDS WHAT, by identity only (WALKS-37-40-PLAN §3): `%{member_key =>
  [labels]}` over every list the page declares, read from `state` (the synced
  blob; a collection list with no mirror in it is read from its collection).
  A holder known only by a typed name is not in it – never a name matched
  back to a person. No clock and no list names: the cheap read the guest
  list, the chase and the home rail can afford.
  """
  def holders_from(ast, state, build_id) when is_map(ast) and is_map(state) do
    ast
    |> specs()
    |> Enum.flat_map(fn spec ->
      rows = rows_for(build_id, ast, state, spec.source)
      fills = if spec.via, do: rows_for(build_id, ast, state, spec.via.source), else: []
      parse_items(rows, fills, spec, 0)
    end)
    |> Enum.reduce(%{}, fn item, acc ->
      Enum.reduce(item.people, acc, fn
        %{key: k}, acc when is_binary(k) and k != "" -> Map.update(acc, k, [item.item], &Enum.uniq(&1 ++ [item.item]))
        _, acc -> acc
      end)
    end)
  rescue
    _ -> %{}
  end

  def holders_from(_, _, _), do: %{}

  # ── what each list is CALLED (owner, Sep 30 2026) ─────────────────────────

  @doc """
  Every list's name as the host knows it, by source: the title of the
  section that shows it ("What are you bringing?", "Carpool") – the host's
  own words, so renaming the section renames the list everywhere Mimi speaks
  of it – else an appointment board's own title, else the source key made
  readable ("dishes" → "Dishes"). A page may have several lists (the
  pointer is a map or a LIST), and the desk, the alerts and the lanes all
  need to say WHICH one.

  `state` resolves a title held in a word slot (`$state._c12`); nil reads
  the tree's own seeds.
  """
  def list_names(ast, state \\ nil)

  def list_names(ast, state) when is_map(ast) do
    state = if is_map(state), do: state, else: Map.get(ast, "state") || %{}
    sources = ast |> specs() |> Enum.map(& &1.source) |> Enum.uniq()
    found = titles_by_source(ast, state, sources)
    Map.new(sources, fn s -> {s, Map.get(found, s) || readable(s)} end)
  rescue
    _ -> %{}
  end

  def list_names(_, _), do: %{}

  @doc """
  The items on the lists that are about FOOD, for the watcher asking "is
  anyone bringing a vegetarian dish?" (owner, Sep 30 2026). With several
  lists, a carpool's seats and a shift called "vegan table setup" are not
  dishes. A list is about food when its items carry dish tags, or its name
  or items speak of food. One list, or no list that reads as food, keeps
  every item as before – silence is that watcher's worst failure, so it
  never loses a list it cannot tell apart.
  """
  def food_items(items) when is_list(items) do
    lists = Enum.group_by(items, &(Map.get(&1, :list) || "list"))

    food =
      lists
      |> Enum.filter(fn {_list, its} ->
        Enum.any?(its, &(List.wrap(Map.get(&1, :diet)) != [])) or
          Autogenesis.Shape.food_text?(Enum.join([Map.get(hd(its), :list_name) || "" | Enum.map(its, &to_string(Map.get(&1, :item)))], " "))
      end)
      |> Enum.flat_map(&elem(&1, 1))

    if map_size(lists) <= 1 or food == [], do: items, else: food
  end

  def food_items(other), do: other

  @doc """
  The lists a SeatingChart draws: places at a table, never things anybody
  brings. A seated dinner's one list is its tables, and the food watcher read
  them as the dishes – "1 vegetarian coming – nothing vegetarian on the list"
  at a restaurant's set menu, with a Blast asking guests to bring a dish
  (WALK-LOG Journey 37, Found broken 1). Takes a build or a decoded page.
  """
  def seat_lists(%{raw_code: json}) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{} = ast} -> seat_lists(ast)
      _ -> MapSet.new()
    end
  end

  def seat_lists(%{} = ast) do
    ast
    |> collect_charts()
    |> Enum.map(&board_source(Map.get(&1, "data_source")))
    |> Enum.reject(&is_nil/1)
    |> MapSet.new()
  end

  def seat_lists(_), do: MapSet.new()

  defp collect_charts(%{"type" => "SeatingChart"} = node), do: [node]
  defp collect_charts(%{} = m), do: Enum.flat_map(m, fn {_k, v} -> collect_charts(v) end)
  defp collect_charts(l) when is_list(l), do: Enum.flat_map(l, &collect_charts/1)
  defp collect_charts(_), do: []

  @doc "Whether the page has more than one list."
  def several?(ast), do: length(specs(ast)) > 1

  # Where each list is SHOWN, best first: the list itself before a view of
  # it, a block that lists the items (a List, a Table, a board…) before a
  # picker that only offers them; then Plans before Memories before an inner
  # screen, then page order. A host-only section never names it. A list
  # shown through a view built on it (a derived key) is shown all the same.
  @listing_types ~w(List Table Grid SlotBoard Checklist Agenda Kanban Carousel SeatingChart Calendar)

  defp titles_by_source(ast, state, sources) do
    screens = Map.get(ast, "screens")
    initial = Map.get(ast, "initial_screen")

    roots =
      if is_map(screens) and map_size(screens) > 0 do
        Enum.sort_by(screens, fn {name, _} ->
          cond do
            name == initial -> 0
            name == "after" -> 1
            true -> 2
          end
        end)
      else
        [{"ui", Map.get(ast, "ui")}]
      end

    # Each source's readers, and the actions that claim on it: the block
    # people CLAIM from names the list over one that only shows it (a shift
    # rota's runsheet reads the same shifts – automation test, Sep 30 2026).
    claimers = claim_actions(ast)
    readers = ast |> readers_of(sources) |> Map.new(fn {src, names} -> {src, {names, Map.get(claimers, src, [])}} end)

    roots
    |> Enum.with_index()
    |> Enum.flat_map(fn {{_name, root}, page_rank} -> seen_in(root, nil, false, state, readers, page_rank) end)
    |> Enum.with_index()
    |> Enum.group_by(fn {{src, _title, _score, _rank}, _i} -> src end)
    |> Map.new(fn {src, hits} ->
      {{_src, title, _score, _rank}, _i} =
        Enum.min_by(hits, fn {{_s, _t, score, rank}, i} -> {-score, rank, i} end)

      {src, title}
    end)
  end

  # The actions that CLAIM on each source: they write the pointer's sign-up
  # rows (`via`), or the source itself stamped with the caller.
  defp claim_actions(ast) do
    actions = (Map.get(ast, "actions") || %{}) |> Enum.filter(fn {k, _} -> is_binary(k) end) |> Map.new(fn {k, a} -> {k, Jason.encode!(a)} end)

    ast
    |> specs()
    |> Enum.group_by(& &1.source)
    |> Map.new(fn {src, specs} ->
      marks =
        Enum.flat_map(specs, fn
          %{via: %{source: v}} when is_binary(v) -> [~s("#{v}")]
          _ -> []
        end)

      ids =
        for {id, json} <- actions,
            Enum.any?(marks, &String.contains?(json, &1)) or
              (String.contains?(json, ~s("target":"#{src}")) and String.contains?(json, "$context.caller")),
            do: id

      {src, ids}
    end)
  rescue
    _ -> %{}
  end

  defp fires_any?(node, ids) do
    json = Jason.encode!(node)
    Enum.any?(ids, &(String.contains?(json, ~s("action_id":"#{&1}")) or String.contains?(json, ~s("action":"#{&1}"))))
  end

  # Each source and the names it is read under: itself first, then every
  # derived key built on it – directly or through another view (the potluck
  # shows `courses` as `courses_filled` → `courses_flagged`).
  defp readers_of(ast, sources) do
    derived = (Map.get(ast, "derived_keys") || %{}) |> Enum.filter(fn {k, _} -> is_binary(k) end) |> Map.new(fn {k, d} -> {k, Jason.encode!(d)} end)

    Map.new(sources, fn src -> {src, [src | views_of([src], derived, [])]} end)
  end

  defp views_of([], _derived, seen), do: Enum.reverse(seen)

  defp views_of([name | rest], derived, seen) do
    pattern = ~r/"(\$state\.)?#{Regex.escape(name)}(\.[^"]*)?"/
    new = for {k, d} <- derived, k not in seen, Regex.match?(pattern, d), do: k
    views_of(rest ++ new, derived, Enum.reverse(new) ++ seen)
  end

  # [{source, title, score, page_rank}] for every node that reads a source.
  defp seen_in(%{} = node, title, gated, state, readers, rank) do
    gated = gated or host_gated?(node)

    title =
      case node do
        %{"type" => t} when t in ["Section", "SlotBoard"] -> title_of(node["title"], state) || title
        _ -> title
      end

    # A host-only tools section never names a list, and on an inner screen
    # only a block that lists the items does (a chart there is not the list).
    counts? = is_binary(title) and not gated and (rank < 2 or node["type"] in @listing_types)

    here =
      if counts? do
        # (Not a `for`: a bound `direct = …` there is a filter too, and would
        # drop every block that shows the list through a view.)
        Enum.flat_map(readers, fn {src, {[own | views], claim_ids}} ->
          direct = reads?(node, own)

          if direct or Enum.any?(views, &reads?(node, &1)) do
            # The list itself beats a view of it (a "still needed" subset, my
            # own booking), a listing beats a picker, and the listing people
            # claim FROM beats one that only shows the items.
            claims_here? = claim_ids != [] and fires_any?(node, claim_ids)
            score = (if direct, do: 4, else: 0) + (if node["type"] in @listing_types, do: 2, else: 0) + (if claims_here?, do: 1, else: 0)
            [{src, title, score, rank}]
          else
            []
          end
        end)
      else
        []
      end

    here ++
      Enum.flat_map(node, fn
        {k, v} when k in ["children", "template", "slots", "tabs", "items", "content_nodes"] -> seen_in(v, title, gated, state, readers, rank)
        {_k, v} when is_list(v) or is_map(v) -> seen_nested(v, title, gated, state, readers, rank)
        _ -> []
      end)
  end

  defp seen_in(list, title, gated, state, readers, rank) when is_list(list),
    do: Enum.flat_map(list, &seen_in(&1, title, gated, state, readers, rank))

  defp seen_in(_, _title, _gated, _state, _readers, _rank), do: []

  # Under some other prop: only UI nodes inside it are walked.
  defp seen_nested(v, title, gated, state, readers, rank) when is_list(v),
    do: Enum.flat_map(v, &seen_nested(&1, title, gated, state, readers, rank))

  defp seen_nested(%{"type" => _} = v, title, gated, state, readers, rank), do: seen_in(v, title, gated, state, readers, rank)
  defp seen_nested(_, _title, _gated, _state, _readers, _rank), do: []

  # A block only hosts see: its tools, not the list's name.
  defp host_gated?(node) do
    Enum.any?(["visible_when", "roles"], fn k ->
      case node[k] do
        v when is_binary(v) -> String.contains?(v, ["is_host", "is_owner", "is_cohost"])
        v when is_list(v) -> Enum.any?(v, &(&1 in ["host", "owner", "cohost"]))
        _ -> false
      end
    end)
  end

  # Does this node itself (its own props, not its children) read `source`?
  defp reads?(node, source) do
    Enum.any?(node, fn
      {k, v} when k in ["data_source", "options", "options_source", "source", "collection"] and is_binary(v) ->
        v == source or Regex.match?(~r/\$state\.#{Regex.escape(source)}(?![A-Za-z0-9_])/, v)

      _ ->
        false
    end)
  end

  defp title_of(t, state) when is_binary(t) do
    text =
      case t do
        "$state." <> key -> Map.get(state, key)
        other -> other
      end

    cond do
      not is_binary(text) -> nil
      String.contains?(text, "$") -> nil
      String.trim(text) == "" -> nil
      true -> text |> String.trim() |> String.slice(0, 60)
    end
  end

  defp title_of(_, _), do: nil

  defp readable(source) do
    source |> String.replace("_", " ") |> String.trim() |> String.capitalize()
  end

  # An item whose time has gone by is history, not something still open.
  defp put_past(%{at: %NaiveDateTime{} = at} = item, now), do: Map.put(item, :past?, NaiveDateTime.compare(at, now) == :lt)
  defp put_past(%{at: %Date{} = d} = item, now), do: Map.put(item, :past?, Date.compare(d, NaiveDateTime.to_date(now)) == :lt)
  defp put_past(item, _now), do: item

  @doc """
  Where a claim list actually LIVES — `:state` or `:collection`.

  SEAT-PLAN §2: a host assigning somebody to a seat has to WRITE where the
  truth is, and that is not the same question `rows_for/4` answers. A
  collection-backed list is hydrated INTO state by its on_mount
  collection_query, so "state has rows" proves nothing — writing there would
  update the screen and lose the seat on the next load. The declaration is
  the only reliable signal, so it is the one used.
  """
  def storage(ast, source) do
    if collection?(ast, source), do: :collection, else: :state
  rescue
    _ -> :state
  end

  # The synced state blob first (a collection-backed key is hydrated there by
  # on_mount collection_query); the collection itself when the key is empty.
  # Same read order as Agenda.rows_for/4.
  defp rows_for(build_id, ast, state, source) do
    case Map.get(state, source) do
      [_ | _] = rows ->
        rows

      _ ->
        if collection?(ast, source), do: Collections.list(build_id, source), else: []
    end
  end

  defp collection?(ast, name) do
    Map.has_key?(Map.get(ast, "collections") || %{}, name) or
      Map.has_key?(Map.get(ast, "schemas") || %{}, name)
  end

  # ====================================================================
  # THE WRITE SIDE OF `needed` (NAV-PLAN §7.6)
  #
  # This module has always READ the quota — `parse_items` computes have/needed
  # and `claimed?: have >= needed` — and nothing enforced it. `unique_by` is
  # one-row-per-VALUE and the compound `match` is one-row-per-(person, thing),
  # so on the QUOTA shape a thirteenth bottle inserted, `have` passed `needed`
  # and a page's "still needed" went negative. A client-side `disabled_when` is
  # not a guard: two people tapping at once both pass it.
  #
  # So the platform enforces the declaration it already reads, the same way the
  # RSVP cap is enforced from one declaration. No new AST vocabulary: a page
  # that declares the pointer gets the guard, including every page that already
  # shipped.
  # ====================================================================

  @doc """
  The pointer, but only when `source` is the FILLS list of a quota claim —
  i.e. when a write to `source` is somebody taking one of the things.

  nil for the one-holder shape (that is `unique_by`'s job), and nil when the
  write is going somewhere else entirely.
  """
  def quota_spec(ast, source) when is_binary(source) do
    ast |> declared_specs() |> Enum.find(&match?(%{via: %{source: ^source}}, &1))
  rescue
    _ -> nil
  end

  def quota_spec(_ast, _source), do: nil

  @doc """
  The ITEM rows — the list that says how many of each are needed. Read the same
  way every other reader here reads: the synced blob first, the collection when
  the key is empty.
  """
  def item_rows(ast, build_id, state), do: item_rows(ast, build_id, state, spec(ast))

  @doc "The same for one list: `spec` names which (a page may have several)."
  def item_rows(ast, build_id, state, %{source: source}) do
    rows_for(build_id, ast, state, source)
  rescue
    _ -> []
  end

  def item_rows(_ast, _build_id, _state, _spec), do: []

  @doc """
  Pure: would this record be one fill too many?

  `items` are the rows carrying `needed`, `fills` the EXISTING fills (the caller
  passes the authoritative list it already loaded, so the count is the one the
  single-writer closure just read), `record` the fill about to be written.

  Answers false whenever it cannot be sure: a record with no key, or a key that
  matches no item row. A fill pointing at nothing is a different defect and it
  belongs to the validator; refusing it here would be a guess.
  """
  def quota_reached?(%{via: via} = spec, items, fills, record)
      when is_map(via) and is_map(record) and is_list(items) and is_list(fills) do
    key = blank_to_nil(to_text(Map.get(record, via.key)))

    row =
      key &&
        Enum.find(items, fn r ->
          is_map(r) and to_text(Map.get(r, via.match)) == key
        end)

    if is_map(row) do
      have =
        fills
        |> Enum.filter(fn f -> is_map(f) and to_text(Map.get(f, via.key)) == key end)
        |> fill_count(via)

      # And what THIS fill brings: one, or – with `via.qty` – its own count,
      # so a party of three cannot take the last seat at a table of four
      # that already seats two (WALKS-37-40-PLAN §2).
      have + fill_count([record], via) > needed_for(row, spec)
    else
      false
    end
  end

  def quota_reached?(_spec, _items, _fills, _record), do: false

  @doc """
  The label of the item a fill points at, for the refusal message. "" when it
  cannot be named.
  """
  def item_label(%{via: via} = spec, items, record) when is_map(via) and is_map(record) do
    key = blank_to_nil(to_text(Map.get(record, via.key)))

    row =
      key &&
        Enum.find(items, fn r ->
          is_map(r) and to_text(Map.get(r, via.match)) == key
        end)

    if is_map(row), do: label_text(Map.get(row, spec.item)), else: ""
  end

  def item_label(_spec, _items, _record), do: ""

  @doc """
  An item's name as a person reads it. A list whose item IS a day (the Meal
  Train's nights, a rota's dates) stores "2026-10-07"; every sentence built
  from it – the desk's "Tell me when someone takes …", a reminder's "you're
  on …", the host's notice – said the machine's date (walk, Journey 36). A
  bare ISO date reads as the platform's short date ("Wed, Oct 7"); anything
  else is the row's own words.
  """
  def label_text(v) do
    case to_text(v) do
      <<_::binary-size(4), "-", _::binary-size(2), "-", _::binary-size(2)>> = iso -> Autogenesis.Announce.long_date(iso)
      s -> s
    end
  end

  @doc """
  Pure: rows (+ the fills list for the quota shape) → items.
  """
  def parse_items(rows, fills, spec, offset_minutes \\ 0)

  def parse_items(rows, fills, spec, offset_minutes) when is_list(rows) and is_list(fills) do
    rows = Enum.filter(rows, &is_map/1)
    at_field = Map.get(spec, :at)
    by_key = if spec.via, do: index_fills(fills, spec.via), else: %{}

    rows
    |> Enum.flat_map(fn row ->
      label = label_text(Map.get(row, spec.item))

      if label == "" or needed_for(row, spec) == 0 do
        []
      else
        needed = needed_for(row, spec)
        {have, people, fill_text} = fills_for(row, spec, by_key)
        holders = Enum.map(people, & &1.name)
        diet = diet_for(row, spec, by_key, have)
        # What has actually been taken — the fills on a quota row, the row
        # itself once someone holds it. An empty slot contributes nothing.
        taken_text = if spec.via, do: fill_text, else: if(have > 0, do: row_text(row), else: "")

        [
          %{
            item: label,
            text: String.trim(row_text(row) <> " " <> fill_text),
            taken_text: taken_text,
            category: spec.category && blank_to_nil(to_text(Map.get(row, spec.category))),
            needed: needed,
            have: have,
            claimed?: have >= needed,
            # The dish tags of what is actually IN, on the same rule as
            # taken_text: an empty slot contributes nothing, because a course
            # nobody has claimed cannot feed anybody.
            diet: diet,
            holders: holders,
            # GOOD-CASE §0: the same holders, WITH the member key where the
            # platform actually has one. `key` is nil unless the row carries a
            # stored "member_key" — it is never inferred by matching a name
            # against the roster, which is the guess this platform refuses
            # everywhere else and which breaks the first time two guests are
            # both called Sam. A per-person nudge is offered only for a row
            # that carries a key; everything else is still perfectly usable by
            # a message that names people in text.
            people: people,
            # DAYS-AND-SLOTS-PLAN §B: which list it is on (a page may have
            # several), and when it happens – a NaiveDateTime on the event's
            # clock, a Date for an all-day item, nil when the list has no time.
            list: Map.get(spec, :source),
            # An appointment board's slot, rather than a declared list's item.
            board?: Map.get(spec, :board) == true,
            at: at_field && at_of(Map.get(row, at_field), offset_minutes)
          }
        ]
      end
    end)
  end

  def parse_items(_, _, _, _), do: []

  defp at_of(value, offset) do
    case Autogenesis.Agenda.parse_when(value, offset) do
      {at, _all_day} -> at
      _ -> nil
    end
  end

  defp index_fills(fills, via) do
    fills
    |> Enum.filter(&is_map/1)
    |> Enum.group_by(fn f -> to_text(Map.get(f, via.key)) end)
  end

  # One-per-row: the holder field carries it, or the legacy "claimed" boolean.
  # Tags off the claimed thing: the fill rows on a quota list, the row itself
  # once somebody holds it. Nothing declared -> [], and the watcher falls back
  # to the words.
  # `spec` is READ here, never matched on: parse_items/3 is public and is the
  # pure half callers build a spec by hand for, so a map predating this field
  # simply has no :diet key. Matching %{diet: _} raised FunctionClauseError on
  # five of those in the suite.
  defp diet_for(row, spec, by_key, have) do
    case Map.get(spec, :diet) do
      f when is_binary(f) -> tags_from(row, spec, by_key, have, f)
      _ -> []
    end
  end

  defp tags_from(row, %{via: nil}, _by_key, have, f) when have > 0,
    do: Needs.normalize_dish(Map.get(row, f))

  defp tags_from(_row, %{via: nil}, _by_key, _have, _f), do: []

  defp tags_from(row, %{via: via}, by_key, _have, f) do
    by_key
    |> Map.get(to_text(Map.get(row, via.match)), [])
    |> Enum.flat_map(fn fill -> Needs.normalize_dish(Map.get(fill, f)) end)
    |> Enum.uniq()
  end

  defp tags_from(_row, _spec, _by_key, _have, _f), do: []

  defp fills_for(row, %{via: nil} = spec, _by_key) do
    who = to_text(Map.get(row, spec.holder))
    # A board's slot is booked while its `available` field is false.
    booked? = is_binary(Map.get(spec, :available)) and Map.get(row, spec.available) == false
    claimed = who != "" or booked? or truthy?(Map.get(row, "claimed"))
    people = if who == "", do: [], else: [person(who, row, Map.get(spec, :holder_key))]
    {if(claimed, do: 1, else: 0), people, ""}
  end

  # Quota: count the fill rows keyed back at this row.
  defp fills_for(row, %{via: via}, by_key) do
    mine = Map.get(by_key, to_text(Map.get(row, via.match)), [])

    people =
      mine
      |> Enum.map(fn fill -> person(to_text(Map.get(fill, via.who)), fill, Map.get(via, :who_key)) end)
      |> Enum.reject(&(&1.name == ""))

    text = mine |> Enum.map(&row_text/1) |> Enum.join(" ")
    {fill_count(mine, via), people, text}
  end

  # How much a set of fills covers: one each, or – with `via.qty` declared –
  # the quantity each one carries (a missing or junk quantity is still one).
  defp fill_count(fills, %{qty: q}) when is_binary(q) do
    Enum.reduce(fills, 0, fn f, acc ->
      n =
        case Map.get(f, q) do
          n when is_integer(n) and n > 0 -> n
          n when is_float(n) and n > 0 -> round(n)
          s when is_binary(s) ->
            case Integer.parse(String.trim(s)) do
              {n, _} when n > 0 -> n
              _ -> 1
            end

          _ -> 1
        end

      acc + n
    end)
  end

  defp fill_count(fills, _via), do: length(fills)

  # WHERE A KEY COMES FROM, in order, and nowhere else:
  #
  #   1. the reserved `"member_key"` the row was STAMPED with — `claim_assign`
  #      writes it when a host seats somebody;
  #   2. the field the pointer DECLARES as the identity field (`holder_key` /
  #      `via.who_key`), which is the one an ordinary guest's own claim fills.
  #      Nearly every generated claim action already writes
  #      `$context.caller_id` somewhere on the row; before this the platform
  #      simply had no way of being told which field that was.
  #
  # Never a name matched back against the roster. A row with neither returns
  # nil, which is the honest answer.
  defp person(name, row, key_field) do
    key = stamped_key(row) || declared_key(row, key_field)

    # A "key" that is just the display name over again is not an identity. It
    # means the declaration is wrong (both fields point at the same column),
    # and addressing somebody on the strength of it would be the very
    # name-matching this refuses. The validator rejects that declaration; this
    # is the read-side backstop for a build that already shipped with it.
    %{name: name, key: if(key == name, do: nil, else: key)}
  end

  defp stamped_key(row), do: blank_to_nil(to_text(Map.get(row, "member_key")))

  defp declared_key(row, field) when is_binary(field),
    do: blank_to_nil(to_text(Map.get(row, field)))

  defp declared_key(_row, _), do: nil

  @doc """
  UX-AUDIT-5 M1: the member key a claim row (or a quota fill) carries, by
  exactly the rule `people` reads it – the stamped `"member_key"`, else the
  declared identity field – and nil when the "key" is only the display name
  over again. `ClaimRelease` frees a row on this answer, so the row a host
  sees named on the bring list and the row a no frees are the same row.
  """
  def member_key_of(row, name_field, key_field) when is_map(row) do
    name = if is_binary(name_field), do: to_text(Map.get(row, name_field)), else: ""
    person(name, row, key_field).key
  end

  def member_key_of(_row, _name_field, _key_field), do: nil

  # How many this item needs. A row that SAYS none – 0, or false (MANUAL-
  # LIFECYCLE-AUDIT F99, Journey 75: a kit line needs somebody to restock it
  # only while it is running low, `"needed": "low"`) – needs nobody: it is
  # no job, never chased, and a fill for it is one too many. A row that says
  # nothing needs one.
  defp needed_for(row, spec) do
    case spec.needed && Map.get(row, spec.needed) do
      n when is_integer(n) -> max(n, 0)
      n when is_float(n) -> max(trunc(n), 0)
      true -> 1
      false -> 0

      s when is_binary(s) ->
        case Integer.parse(String.trim(s)) do
          {n, _} -> max(n, 0)
          _ -> 1
        end

      _ ->
        1
    end
  end

  @doc """
  The rows still short – what the brief chases and the blast names. An item
  whose time has already gone by is not among them: an unfilled shift that
  ended is history, not an ask.
  """
  def open(items), do: Enum.reject(items, &(&1.claimed? or Map.get(&1, :past?) == true))

  @doc "Items grouped by declared category; nil-category rows land under \"\"."
  def by_category(items), do: Enum.group_by(items, &(&1.category || ""))

  @doc "How many claims are still open across the list."
  def open_count(items), do: items |> open() |> Enum.map(&max(&1.needed - &1.have, 0)) |> Enum.sum()

  @doc """
  Everything the claim rows say about themselves, one string — the haystack
  `Watchers.coverage/3` falls back to when there is no pointer.
  """
  def text(items), do: items |> Enum.map(& &1.text) |> Enum.join(" | ")

  @doc "Only what has actually been claimed or brought, one string."
  def taken_text(items),
    do: items |> Enum.map(& &1.taken_text) |> Enum.reject(&(&1 == "")) |> Enum.join(" | ")

  @doc """
  Every DISH TAG carried by what has actually been claimed, as a MapSet.

  `Watchers.coverage/3` crosses this against the guests' declared needs. Empty
  when the page declares no `diet` field, which is the signal to fall back to
  reading the row's words.
  """
  def taken_diet(items) when is_list(items),
    do: items |> Enum.flat_map(&Map.get(&1, :diet, [])) |> MapSet.new()

  def taken_diet(_), do: MapSet.new()

  # ── helpers ────────────────────────────────────────────────────────────────

  # Every string a row holds (label, dish, dietary, note, tags…), one line.
  defp row_text(row) when is_map(row) do
    row
    |> Enum.flat_map(fn
      {_k, v} when is_binary(v) -> [v]
      {_k, l} when is_list(l) -> Enum.filter(l, &is_binary/1)
      _ -> []
    end)
    |> Enum.join(" ")
  end

  defp row_text(_), do: ""

  defp truthy?(true), do: true
  defp truthy?("true"), do: true
  defp truthy?(1), do: true
  defp truthy?(_), do: false

  defp decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

  defp to_text(nil), do: ""
  defp to_text(s) when is_binary(s), do: String.trim(s)
  defp to_text(other), do: to_string(other)

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(s), do: s
end
