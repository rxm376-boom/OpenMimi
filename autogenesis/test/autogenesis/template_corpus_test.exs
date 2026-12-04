defmodule Autogenesis.TemplateCorpusTest do
  @moduledoc """
  The compiled corpus must be exactly what is on disk.

  `Autogenesis.Templates` bakes every template into a module attribute at
  compile time, so nothing is read at runtime — which means a template that
  gets into the corpus stays there, invisibly, until something forces a
  recompile.

  That happened. `@templates_dir` pointed at `Application.app_dir/2`, and mix
  copies `priv/` into `_build` WITHOUT removing files deleted from source, so
  three deleted templates were still being compiled in. Two were
  `category: "profile"` and therefore inert; the third (`autogenesis-live`,
  carrying the pre-SKELETON category "utility") only announced itself by failing
  the build months later. A deleted template with a VALID archetype would have
  gone on being routable in silence. This is the guard for that.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ComponentReference
  alias Autogenesis.SeedStrip
  alias Autogenesis.Templates

  @source_dir Path.expand("../../priv/templates", __DIR__)

  # The SLUG each file declares, which need not be its filename: a rewritten
  # exemplar may keep its old slug so it does not strand the routing and links
  # that name it.
  defp slugs_on_disk do
    @source_dir
    |> File.ls!()
    |> Enum.filter(&String.ends_with?(&1, ".json"))
    |> Enum.map(fn name ->
      @source_dir |> Path.join(name) |> Autogenesis.SourceText.read!() |> Jason.decode!() |> Map.get("slug")
    end)
  end

  # `list_summaries/0` is @offerable — @hidden_slugs are already
  # filtered out of it — so it cannot answer "what is in the corpus".
  # `get_by_slug/1` searches the whole of @templates and `count/0` is its
  # length, and together those pin the corpus exactly.
  test "every template on disk reached the corpus" do
    missing = Enum.reject(slugs_on_disk(), &Templates.get_by_slug/1)

    # @external_resource is registered per EXISTING file, so a template added
    # without touching templates.ex is invisible to routing while
    # validate_templates.exs reports it as fine.
    assert missing == [],
           "on disk but not compiled in: #{inspect(missing)} — " <>
             "make a CONTENT edit to lib/autogenesis/templates.ex and recompile — " <>
               "@external_resource only registers files that existed at compile time, " <>
               "and `touch` alone is not enough because the compiler digests the source"
  end

  test "and nothing else did" do
    # With every disk template resolving, an equal count leaves no room for a
    # phantom. This is the assertion that would have caught the stale _build
    # copies before they became a build failure.
    assert Templates.count() == length(slugs_on_disk()),
           "the corpus and priv/templates disagree — check for a stale copy under _build"
  end

  # EVERY EVENT HAS A MEMORIES PAGE (owner, Sep 25 2026). The corpus is what
  # the model imitates, so every file carries the page itself, raw, on disk –
  # the record exemplar and the shells included – rather than leaving it to
  # MemoriesPageRepair at clone time. And the page holds the section it exists
  # for.
  test "every template has a Memories page with a memories section on it" do
    offenders =
      for {name, doc} <- docs_on_disk(),
          problem = memories_page_problem(get_in(doc, ["ast", "screens"])),
          problem != nil,
          do: "#{name}: #{problem}"

    assert offenders == [], Enum.join(offenders, "\n")
  end

  defp memories_page_problem(%{"after" => %{} = page}) do
    if has_memories_section?(page), do: nil, else: ~s(its Memories page has no role "memories" Section)
  end

  defp memories_page_problem(_), do: ~s(no Memories page – a screen named "after")

  defp has_memories_section?(%{"type" => "Section", "role" => "memories"}), do: true

  defp has_memories_section?(%{"children" => kids}) when is_list(kids),
    do: Enum.any?(kids, &has_memories_section?/1)

  defp has_memories_section?(_), do: false

  # WALK, Journey 35: the Meal Train's "Who cooked" and the trail race's finish
  # board drew rows with no names and no numbers. A board that GROUPS reads
  # `source` – `data_source` is rows already counted, so `group_by` on it is
  # ignored – and it groups by a field its rows carry ("name" on meals whose
  # field is `cook_name`). Eleven Memories boards across the gallery were
  # blank that way.
  test "a board that groups reads `source`, by a field its rows carry" do
    offenders =
      for {name, doc} <- docs_on_disk(),
          ast = doc["ast"] || %{},
          node <- grouping_boards(ast),
          problem = board_problem(node, ast),
          problem != nil,
          do: "#{name}: #{problem}"

    assert offenders == [], Enum.join(offenders, "\n")
  end

  # The review of Journey 35: the walk's silent-auction fix wrote `"max"`
  # twice on one board. Every JSON reader here keeps the last and says
  # nothing, so a second, different value would win silently.
  test "no template names a key twice in one object" do
    offenders =
      for name <- @source_dir |> File.ls!() |> Enum.filter(&String.ends_with?(&1, ".json")),
          text = @source_dir |> Path.join(name) |> Autogenesis.SourceText.read!(),
          key <- text |> Jason.decode!(objects: :ordered_objects) |> duplicate_keys(),
          do: "#{name}: #{key}"

    assert offenders == [], Enum.join(offenders, "\n")
  end

  # The review of Journey 35: exemplars wrote "desc" and the trail race's
  # finish board "asc" – neither in the doctrine's list, and the board drew
  # the slowest first. A template teaches the spelling the model copies.
  test "a board's sort is one the doctrine names" do
    offenders =
      for {name, doc} <- docs_on_disk(),
          sort <- board_sorts(doc["ast"] || %{}),
          sort not in ~w(value_desc value_asc label_asc label_desc),
          do: "#{name}: #{inspect(sort)}"

    assert offenders == [], Enum.join(offenders, "\n")
  end

  defp board_sorts(%{"type" => t, "sort" => s} = n) when t in ~w(Leaderboard Chart Funnel Sparkline),
    do: [s | board_sorts(Map.delete(n, "sort"))]

  defp board_sorts(%{} = n), do: n |> Map.values() |> Enum.flat_map(&board_sorts/1)
  defp board_sorts(l) when is_list(l), do: Enum.flat_map(l, &board_sorts/1)
  defp board_sorts(_), do: []

  defp duplicate_keys(%Jason.OrderedObject{values: kvs}) do
    keys = Enum.map(kvs, &elem(&1, 0))
    (keys -- Enum.uniq(keys)) ++ Enum.flat_map(kvs, &duplicate_keys(elem(&1, 1)))
  end

  defp duplicate_keys(l) when is_list(l), do: Enum.flat_map(l, &duplicate_keys/1)
  defp duplicate_keys(_), do: []

  defp grouping_boards(%{"type" => t, "group_by" => g} = n) when t in ~w(Leaderboard Sparkline Chart) and is_binary(g),
    do: [n | grouping_boards(Map.delete(n, "group_by"))]

  defp grouping_boards(%{} = n), do: n |> Map.values() |> Enum.flat_map(&grouping_boards/1)
  defp grouping_boards(l) when is_list(l), do: Enum.flat_map(l, &grouping_boards/1)
  defp grouping_boards(_), do: []

  defp board_problem(%{"source" => "$state." <> key, "group_by" => field}, ast) do
    fields = row_fields(ast, key)
    if fields == [] or field in fields, do: nil, else: "#{key} grouped by #{inspect(field)}, but its rows carry #{inspect(fields)}"
  end

  defp board_problem(%{"source" => _}, _ast), do: nil
  defp board_problem(%{"data_source" => ds, "group_by" => g}, _ast), do: "#{ds} grouped by #{inspect(g)} through data_source, which never groups"
  defp board_problem(_, _), do: nil

  # The fields a key's rows carry: its seed rows, and every write into it
  # (a collection insert or upsert, an array append).
  defp row_fields(ast, key) do
    seeded =
      case get_in(ast, ["state", key]) do
        rows when is_list(rows) -> for %{} = r <- rows, k <- Map.keys(r), do: k
        _ -> []
      end

    (seeded ++ written_fields(ast, key)) |> Enum.uniq()
  end

  defp written_fields(%{} = n, key) do
    own =
      if n["collection"] == key or n["target"] == key do
        case n["value_source"] || n["value"] || n["item"] do
          %{} = v -> Map.keys(v)
          _ -> []
        end
      else
        []
      end

    # A collection insert carries the platform's own stamp too: who added
    # it and when (the executor's ATTRIBUTION) – what a board ranks people
    # by when two share a name (F74, Journey 63).
    own = if n["collection"] == key and n["type"] in ["collection_insert", "collection_upsert"], do: own ++ ~w(created_by created_at), else: own

    own ++ (n |> Map.values() |> Enum.flat_map(&written_fields(&1, key)))
  end

  defp written_fields(l, key) when is_list(l), do: Enum.flat_map(l, &written_fields(&1, key))
  defp written_fields(_, _), do: []

  # ── EVENT-IMAGE-PLAN: the motif a gallery clone inherits ─────────────────

  # WALK-LOG Journey 31: Camping Weekend's big title read `camp_name`, so a
  # copy opened as "Wasdale Head Camping Weekend" and never followed the
  # host's rename – the platform's headline rule (`Autogenesis.Headline`)
  # reads `event_name` only. A big-title EditInline names the event, so it
  # reads that key. The jar's headline is its goal, not its name; the
  # listening party's album is a second big title under the name.
  @headline_not_the_name ~w(oops-exchange listening-party)

  test "a template's big title is the event's name, so it follows a rename" do
    offenders =
      for name <- File.ls!(@source_dir),
          String.ends_with?(name, ".json"),
          t = @source_dir |> Path.join(name) |> Autogenesis.SourceText.read!() |> Jason.decode!(),
          t["slug"] not in @headline_not_the_name,
          v <- big_title_values(get_in(t, ["ast", "screens"])),
          String.starts_with?(v, "$state."),
          v != "$state.event_name",
          uniq: true,
          do: "#{t["slug"]} (#{v})"

    assert offenders == [], "big titles not on $state.event_name: #{Enum.join(offenders, ", ")}"
  end

  defp big_title_values(%{"type" => "EditInline", "variant" => variant, "value" => v} = n)
       when variant in ["display", "heading", "h1", "h2"] and is_binary(v),
       do: [v | big_title_values(Map.delete(n, "value"))]

  defp big_title_values(%{} = n), do: n |> Map.values() |> Enum.flat_map(&big_title_values/1)
  defp big_title_values(l) when is_list(l), do: Enum.flat_map(l, &big_title_values/1)
  defp big_title_values(_), do: []

  test "no offerable template ships a DatePoll the host cannot add a date to" do
    # DATEPOLL GUARANTEE. The component hangs the vote and the owner's lock-in
    # and has NO built-in "add a date", and `options` binds a plain $state
    # array with no Edit Mode CRUD behind it — so a poll whose page never
    # authored the control welds the host to the days the exemplar guessed.
    # reunion.json shipped exactly that, under an empty state promising "The
    # organiser can put a few autumn weekends on the board".
    bad =
      for {name, doc} <- docs_on_disk(),
          is_map(doc["ast"]),
          {:error, errors} <- [Autogenesis.DatePollValidator.validate(doc["ast"])] do
        "#{name}: #{Enum.join(errors, " | ")}"
      end

    assert bad == [], "templates with an unsettleable date poll:\n" <> Enum.join(bad, "\n")
  end

  # The hidden pre-pivot personal dashboards, where the VIEWER'S OWN location
  # is the right answer — a local dashboard is about where you are standing.
  # An event never is. Named rather than inferred, and the second half of the
  # assertion below refuses to let this list go stale.
  # EMPTY since AFTER-PLAN (Sep 17 2026) deleted local-pulse with the `log`
  # corpus. The list stays: the rule below is what keeps it honest either way.
  @device_weather_ok ~w()

  test "a location topic on an event reads the EVENT's pin, not the viewer's device" do
    # `{"name": "My Location"}` and an empty params map both resolve to the
    # DEVICE, so a guest two cities away read their own forecast under a
    # heading that named the venue — day-of's section was titled "Weather at
    # the venue" and fetched wherever the reader happened to be. Four templates
    # shipped it and the DOCTRINE was the cause: its LOCATION-topics passage was
    # written when a build was a personal app and had never been told that an
    # event has a place of its own.
    #
    # The guard is on the CORPUS because that is where the model learns the
    # shape, and it is mirrored in lint_template.py for the fast loop.
    offenders =
      for {name, doc} <- docs_on_disk(),
          doc["slug"] not in @device_weather_ok,
          is_map(doc["ast"]),
          {id, action} <- Map.get(doc["ast"], "actions") || %{},
          is_map(action),
          action["topic"] in ~w(weather air_quality pollen),
          get_in(action, ["params", "lat"]) != "$context.event.lat" do
        "#{name}: #{id} fetches #{action["topic"]} as #{inspect(action["params"])}"
      end

    assert offenders == [],
           "a weather block that follows the reader instead of the event:\n" <>
             Enum.join(offenders, "\n")

    # AND THE EXEMPTION IS NOT STALE. An exemption list is written mid-pass and
    # never re-read; this is what makes it answer for itself. Each name must
    # still be a template on disk AND still be doing the thing it is exempt for
    # — the day local-pulse binds the event pin (or stops existing), the line
    # comes out.
    slugs = for {_name, doc} <- docs_on_disk(), into: MapSet.new(), do: doc["slug"]

    for slug <- @device_weather_ok do
      assert slug in slugs, "#{slug} is exempt from a rule and is not in the corpus"

      {_n, doc} = Enum.find(docs_on_disk(), fn {_n, d} -> d["slug"] == slug end)

      assert Enum.any?(Map.get(doc["ast"], "actions") || %{}, fn {_id, a} ->
               is_map(a) and a["topic"] in ~w(weather air_quality pollen) and
                 get_in(a, ["params", "lat"]) != "$context.event.lat"
             end),
             "#{slug} no longer needs its exemption — take it off @device_weather_ok"
    end
  end

  test "every template declaring lifecycle tbd carries a DatePoll" do
    # The other half of the guarantee. `clone_template_to_build` runs no
    # intake, no repair and no validator suite, and GALLERY-SHAPE now carries
    # a declared time shape across — so a tbd exemplar with no instrument
    # would clone straight into the hole the generate lane's gate closes.
    bad =
      for {name, doc} <- docs_on_disk(),
          doc["lifecycle"] == "tbd",
          not has_type?(doc["ast"], "DatePoll") do
        name
      end

    assert bad == [], "tbd templates with no way to settle a date: #{inspect(bad)}"
  end

  test "no template declares roles of its own" do
    # Her call, Sep 2026: "roles had a part in the platform when it was about
    # building apps — there's basically no role for them now in this events
    # platform. even in the shift-board example, the coordinator are the hosts
    # and volunteers the guests."
    #
    # An occasion has one axis — the people running it and the people coming to
    # it — and the platform owns it end to end. A page that declares its own two
    # roles has renamed hosts and guests in words the platform cannot read, so
    # the desk, the guest list, the blast audiences and the privacy gates stop
    # seeing who is who. shift-board was the last one and is now host_only.
    #
    # The mechanism itself was deleted on Sep 16 2026 (no old events to keep
    # working): a declared list is dropped by repair and rejected by validation.
    # This guard keeps the exemplars from teaching it back.
    declared =
      for {name, doc} <- docs_on_disk(), is_map(doc["ast"]), doc["ast"]["roles"], do: name

    assert declared == [], "templates declaring a roles list: #{inspect(declared)}"

    # …and the only role ids anywhere are the platform's own.
    stray =
      for {name, doc} <- docs_on_disk(),
          id <- role_ids(doc["ast"]),
          id not in ~w(owner guest participant visitor) do
        "#{name}: #{id}"
      end

    assert stray == [], "role ids that are not the platform's:\n" <> Enum.join(stray, "\n")
  end

  defp role_ids(node) when is_map(node) do
    own =
      for key <- ~w(visible_roles roles),
          v = Map.get(node, key),
          is_list(v),
          id <- v,
          is_binary(id),
          do: id

    own ++ Enum.flat_map(node, fn {_k, v} -> role_ids(v) end)
  end

  defp role_ids(list) when is_list(list), do: Enum.flat_map(list, &role_ids/1)
  defp role_ids(_), do: []

  # ── the venue is the platform's, and a page may not keep a second one ────

  # NO template is allowed the shape below any more. One was: local-pulse's
  # `set_city` wrote the CITY it looked things up in, which is a query
  # parameter and not an event's venue, and naming it here was the point — the
  # rule cannot tell the two apart by inspection (that would be exactly the
  # inference the platform refuses everywhere), so the exception was declared
  # rather than guessed, the same way the claims drift guard names
  # showcase-day. AFTER-PLAN (Sep 17 2026) deleted local-pulse with the rest of
  # the `log` corpus and the exception went with it. The lever stays for the
  # next honest exception.
  @place_in_page_state ~w()

  test "no template stores the event's own venue in page state" do
    # SEVEN templates did, through a `set_venue` action fed by a PlaceInput:
    # bake-sale, date-poll, event-rsvp, food-truck, potluck, salon-booking,
    # yard-sale. Each carried a SECOND venue (and a second markers list) that
    # the platform never saw, so changing the place on the manage screen left
    # the .ics, the share card, the change notice and the map on the old one,
    # and changing it in Event details left the page there. The doctrine has
    # forbidden it in as many words the whole time — which is why the guard
    # belongs on the CORPUS, where the model actually learns the shape.
    #
    # The signature is structural, not a name: a PlaceInput's draft consumed
    # by an `update_state` onto a top-level state key. A place that belongs
    # to the PAGE — a stop on a crawl, a pickup point, a candidate in a vote
    # — lives in a row, so it never matches.
    bad =
      for {name, doc} <- docs_on_disk(),
          name not in @place_in_page_state,
          is_map(doc["ast"]),
          drafts = place_drafts(doc["ast"]),
          drafts != [],
          top = Map.keys(doc["ast"]["state"] || %{}),
          {action, target} <- writes_from(doc["ast"], drafts, top) do
        "#{name}: #{action} writes $state.#{target} from a place picker"
      end

    assert bad == [],
           "pages keeping their own venue (use NextUp, which carries the " <>
             "organizer's editor and writes through the platform):\n" <> Enum.join(bad, "\n")
  end

  # Every $local key a PlaceInput binds.
  defp place_drafts(node) when is_map(node) do
    own =
      if Map.get(node, "type") == "PlaceInput" and is_binary(node["bind"]),
        do: [String.replace_prefix(node["bind"], "$local.", "")],
        else: []

    own ++ Enum.flat_map(node, fn {_k, v} -> place_drafts(v) end)
  end

  defp place_drafts(list) when is_list(list), do: Enum.flat_map(list, &place_drafts/1)
  defp place_drafts(_), do: []

  # …and the top-level state keys an action fills from one. `value_source` is
  # a string on most steps and a MAP on the ones that carry a whole place
  # ({name, lat, lon}) — trip-planner writes that shape, and reading it with
  # to_string/1 raises rather than failing, which is a guard that costs a run
  # instead of catching one.
  defp writes_from(ast, drafts, top) do
    for {name, action} <- ast["actions"] || %{},
        step <- [action | List.wrap(is_map(action) && action["steps"])],
        is_map(step),
        step["type"] == "update_state",
        step["target"] in top,
        src = flatten_source(step["value_source"]),
        Enum.any?(drafts, &String.contains?(src, "$local." <> &1)) do
      {name, step["target"]}
    end
  end

  defp flatten_source(v) when is_binary(v), do: v
  defp flatten_source(v) when is_map(v), do: v |> Map.values() |> Enum.map_join(" ", &flatten_source/1)
  defp flatten_source(v) when is_list(v), do: Enum.map_join(v, " ", &flatten_source/1)
  defp flatten_source(_), do: ""

  defp has_type?(node, t) when is_map(node) do
    Map.get(node, "type") == t or Enum.any?(node, fn {_k, v} -> has_type?(v, t) end)
  end

  defp has_type?(list, t) when is_list(list), do: Enum.any?(list, &has_type?(&1, t))
  defp has_type?(_, _), do: false

  # ── WHERE PARTICIPATION LIVES ─────────────────────────────────────────────
  #
  # DATA-PLAN §3. The storage rule is: SKELETON in a baked $state array,
  # PARTICIPATION THAT ACCUMULATES in a collection, and participation BOUNDED by
  # something you authored may stay in $state. Until this pass the event builder
  # was never shown that rule at all, so the corpus split
  # roughly evenly and there is real debt to work off.
  #
  # This guard exists so the debt cannot GROW while it is being worked off. It
  # flags a $state list that is declared empty and grown at runtime by a step
  # ANY GUEST can fire, which is participation by definition. The exemptions are
  # NAMED rather than inferred, the @assigned_not_self_claimed pattern: a
  # predicate clever enough to tell a roster from a ledger would be a predicate
  # nobody could check.
  #
  # BOUNDED BY THE GROUP — a roster whose length is capped by who turns up, so
  # it cannot grow the synced state without bound and it belongs beside the page
  # it serves. These are permanent. One-row-per-person lists are NOT here: the
  # guard recognises a caller-keyed upsert structurally, which is strictly
  # better than naming them, and three *_prefs entries came straight back out of
  # this list the moment it did.
  @bounded_by_the_group ~w(
    carpool-crew.drivers
    expense-splitter.members game-night.players life-tracker.seats
    score-keeper.players truth-or-dare.players life-tracker.commander_damage
  )
  # COUPLED OR CURATED — the four that were read and decided rather than
  # converted, and the reasons are worth keeping because they are the two
  # honest exceptions to the storage rule.
  #
  # COUPLED: the log row is written in the SAME SEQUENCE as an in-state balance
  # it audits (score-keeper's players, star-bank's members). Today both land in
  # one blob write at the end of the closure, so a balance and its audit row
  # cannot disagree; a collection row lands immediately and separately, which
  # would split them. A ledger that can drift from the balance it explains is
  # worse than a ledger in the wrong store. (score-keeper's is also bounded by
  # a game — finish_game and new_game both clear it.)
  #
  # CURATED: a list the whole group maintains together is authored content, not
  # participation — the doctrine already names this exact shape where it makes
  # `own_only` a deliberate omission, "lists the whole group curates together
  # (a family grocery list)". Items are added and taken off again; there is no
  # growth trend to move.
  @coupled_or_curated ~w(
    score-keeper.log star-bank.ledger
    family-grocery-list.dishes tonight-guide.watchlist
  )

  # THE DEBT — worked off. It held 21 entries when this guard was written; the
  # guard itself removed 11 of them by learning to read a bound it had been
  # told about (max_length, epochs.state, both spellings of a caller-keyed
  # upsert), reading the other seven decided four of them, and three converted.
  # An ADDITION here is the thing the guard exists to prevent.
  @storage_debt ~w()

  test "no NEW participation list is added to a $state array" do
    known =
      MapSet.new(
        @bounded_by_the_group ++ @coupled_or_curated ++ @storage_debt
      )

    found =
      for {name, doc} <- docs_on_disk(),
          ast = doc["ast"] || doc,
          slug = String.replace_suffix(name, ".json", ""),
          key <- ungated_growth_keys(ast),
          do: "#{slug}.#{key}"

    assert MapSet.new(found) |> MapSet.difference(known) |> MapSet.to_list() == [],
           "a new $state list is grown by a step any guest can fire. Participation " <>
             "that accumulates belongs in a collection (DATA-PLAN §3); if this one " <>
             "is bounded by the group, add it to @bounded_by_the_group with that reason."

    # The exemption lists must not outlive what they exempt, or they quietly
    # become documentation of a corpus that no longer exists.
    stale = MapSet.difference(known, MapSet.new(found)) |> MapSet.to_list()

    assert stale == [],
           "these are exempted and no longer match the rule — remove them: #{inspect(stale)}"
  end

  # Lists declared [] in "state" and grown by an insert step that carries no
  # host_only/owner_only anywhere above it, are not one-row-per-person, and are
  # not named by a pointer the platform already understands.
  defp ungated_growth_keys(ast) do
    state = Map.get(ast, "state") || %{}
    bounded = pointer_lists(ast) ++ epoch_reset_keys(ast)

    for {_id, action} <- Map.get(ast, "actions") || %{},
        key <- growth_targets(action, gated?(action)),
        Map.get(state, key) == [],
        key not in bounded,
        uniq: true,
        do: key
  end

  # A key named in "epochs": "state" is emptied by the platform on every
  # rollover, so a round's worth of rows is its whole ceiling. The FOURTH
  # declared bound this guard reads, after the pointer, the caller-keyed upsert
  # and max_length — and like those it is better read than named: it took
  # game-night's results and both of oops-exchange's ledgers off the debt list
  # the moment it existed.
  defp epoch_reset_keys(ast) do
    case Map.get(ast, "epochs") do
      %{"state" => keys} when is_list(keys) -> Enum.filter(keys, &is_binary/1)
      _ -> []
    end
  end

  defp growth_targets(node, gated) when is_map(node) do
    gated = gated or gated?(node)
    type = Map.get(node, "type")
    target = Map.get(node, "target")

    here =
      if type in ~w(array_push array_add array_upsert) and is_binary(target) and target != "" and
           not gated and not per_person?(node) and not ring_buffered?(node) do
        [target |> String.replace_prefix("$state.", "") |> String.split(".") |> hd()]
      else
        []
      end

    here ++ Enum.flat_map(Map.values(node), &growth_targets(&1, gated))
  end

  defp growth_targets(list, gated) when is_list(list),
    do: Enum.flat_map(list, &growth_targets(&1, gated))

  defp growth_targets(_node, _gated), do: []

  defp gated?(node) when is_map(node),
    do: Map.get(node, "host_only") == true or Map.get(node, "owner_only") == true

  defp gated?(_node), do: false

  # One row per person: an upsert matched on the caller cannot grow past the
  # number of people in the event.
  #
  # BOTH SPELLINGS. The executor documents two ways to address a row — a
  # compound "match" map, and match_key + match_value — and the first version of
  # this guard read only the map, so three caller-keyed vote lists
  # (class-quiz.scores, oops-exchange.votes, tonight-guide.votes) counted as
  # unbounded debt. A predicate that knows one of two spellings is a predicate
  # that is wrong about the other.
  defp per_person?(%{"type" => "array_upsert"} = node) do
    [Map.get(node, "match"), Map.get(node, "match_value")]
    |> Jason.encode!()
    |> String.contains?("caller_id")
  end

  defp per_person?(_node), do: false

  # A DECLARED BOUND is a bound. "max_length" keeps only the newest N rows, so a
  # ring-buffered log cannot grow the synced state without limit and belongs
  # exactly where it is. Read rather than taken on trust: five entries of this
  # guard's first debt list turned out to be capped already (band-practice's
  # practice_log at 52, recall's reviews at 500), which is the corpus being
  # right and my classification being wrong.
  defp ring_buffered?(node) when is_map(node) do
    case Map.get(node, "max_length") do
      n when is_integer(n) and n > 0 -> true
      _ -> false
    end
  end

  defp ring_buffered?(_node), do: false

  # Lists the platform already has an opinion about — a claims quota's fills, a
  # poll's votes — are declared, understood and bounded by their declaration.
  # (The epoch-reset keys join these in ungated_growth_keys/1.)
  defp pointer_lists(ast) do
    claims =
      case Map.get(ast, "claims") do
        %{"via" => %{"source" => source}} when is_binary(source) -> [source]
        %{"source" => source} when is_binary(source) -> [source]
        _ -> []
      end

    # Enum, not a comprehension: `pointer = Map.get(...)` in a filter position
    # works only because nil happens to be falsy, which is load-bearing
    # subtlety in a guard somebody will have to read under time pressure.
    others =
      Enum.flat_map(~w(poll agenda memories), fn key ->
        case Map.get(ast, key) do
          pointer when is_map(pointer) ->
            ~w(source votes responses)
            |> Enum.map(&Map.get(pointer, &1))
            |> Enum.filter(&is_binary/1)

          _ ->
            []
        end
      end)

    claims ++ others
  end

  test "a durable list is not written with the step for the other store" do
    # FOUND BY THE STORAGE GUARD ABOVE, and it was a live bug rather than a
    # preference: table-tournament's `advance` was an `array_push` carrying a
    # "collection" prop. array_push never reads that prop — it writes $state —
    # so every bracket result went into $state.results and `load_results`
    # overwrote it from the (empty) collection on the very next mount. A
    # tournament that forgot its own bracket, silently, on reload.
    #
    # Two spellings of the same mistake, both cheap to see and neither visible
    # to any validator: the step carries a prop its own clause ignores, or a
    # collection_query's target is also written in place.
    carrying =
      for {name, doc} <- docs_on_disk(),
          node <- all_nodes(doc["ast"] || %{}),
          is_binary(node["type"]),
          String.starts_with?(node["type"], "array_"),
          is_binary(node["collection"]),
          do: "#{name}: #{node["type"]} carries \"collection\": #{node["collection"]}"

    assert carrying == [],
           "an array_* step ignores \"collection\" and writes $state: " <>
             Enum.join(carrying, ", ")

    clobbered =
      for {name, doc} <- docs_on_disk(),
          ast = doc["ast"] || %{},
          {target, collection} <- query_targets(ast),
          target in in_place_targets(ast),
          do: "#{name}: state.#{target} is queried from #{collection} and also written in place"

    assert clobbered == [],
           "the in-place write is wiped by the query on the next mount: " <>
             Enum.join(clobbered, ", ")
  end

  defp query_targets(ast) do
    for node <- all_nodes(ast),
        node["type"] == "collection_query",
        is_binary(node["target"]),
        is_binary(node["collection"]),
        uniq: true,
        do: {node["target"], node["collection"]}
  end

  defp in_place_targets(ast) do
    for node <- all_nodes(ast),
        is_binary(node["type"]),
        String.starts_with?(node["type"], "array_"),
        is_binary(node["target"]),
        uniq: true,
        do: node["target"] |> String.replace_prefix("$state.", "") |> String.split(".") |> hd()
  end

  test "every seeded row-list carries a stable id on every row" do
    # THE GATE MUST PAIR WITH A GUARD. SeedMerge keys its row merge on "id" and
    # REFUSES to merge a list whose rows do not all carry one — it keeps the
    # live value whole rather than guessing which row is which. That refusal is
    # correct and it is also silent, so a template shipping an id-less seeded
    # list would quietly opt its own events out of skeleton edits: the host asks
    # for a vegetarian course and nothing happens, with no error anywhere.
    #
    # Measured when the merge was written: 68 of 68 seeded row-lists carried an
    # id on every row, so this pins the shape the corpus already has.
    offenders =
      for {name, doc} <- docs_on_disk(),
          {key, value} <- Map.get(doc["ast"] || doc, "state", %{}) || %{},
          is_list(value),
          value != [],
          Enum.all?(value, &is_map/1),
          not Enum.all?(value, fn row -> is_binary(row["id"]) end) do
        "#{name}: state.#{key}"
      end

    assert offenders == [],
           "seeded rows need an \"id\" or SeedMerge silently declines to merge them: " <>
             Enum.join(offenders, ", ")
  end

  defp docs_on_disk do
    @source_dir
    |> File.ls!()
    |> Enum.filter(&String.ends_with?(&1, ".json"))
    |> Enum.map(fn name ->
      {name, @source_dir |> Path.join(name) |> Autogenesis.SourceText.read!() |> Jason.decode!()}
    end)
  end

  test "every declared template motif survives the platform's own validator" do
    # These are hand-authored, and they go through exactly the same whitelist
    # scanner a generated motif does. A fragment that quietly loses a layer
    # would be a template shipping artwork nobody drew.
    bad =
      for {name, doc} <- docs_on_disk(), is_map(doc["motif"]) do
        declared = length(doc["motif"]["layers"] || [])

        case Autogenesis.Motif.parse(doc["motif"]) do
          {:ok, spec} ->
            kept = length(spec["layers"])
            if kept < declared, do: {name, "dropped #{declared - kept} layer(s)"}, else: nil

          {:error, reason} ->
            {name, reason}
        end
      end
      |> Enum.reject(&is_nil/1)

    assert bad == [], "template motifs rejected: #{inspect(bad)}"
  end

  test "a template's declared variant is one the platform can draw" do
    bad =
      for {name, doc} <- docs_on_disk(),
          v = doc["motif_variant"],
          not is_nil(v),
          v not in Autogenesis.Motif.variants(),
          do: {name, v}

    assert bad == [], "unknown motif_variant: #{inspect(bad)}"
  end

  test "a template that declares a variant declares the artwork to go with it" do
    # `photo` and `none` are host choices about an event, not things a template
    # can mean — a template shipping either would be an exemplar with nothing
    # to show and no way to get anything.
    bad =
      for {name, doc} <- docs_on_disk(),
          v = doc["motif_variant"],
          not is_nil(v),
          v not in Autogenesis.Motif.model_variants() or not is_map(doc["motif"]),
          do: {name, v}

    assert bad == [], "templates with a variant they cannot back: #{inspect(bad)}"
  end

  test "every offerable template carries artwork" do
    # A gallery clone never runs intake, so it never generates a motif — the
    # template's own is the only artwork it will ever have. One without it is
    # an event that opens plain.
    offerable = Templates.list_summaries() |> Enum.map(& &1["slug"]) |> MapSet.new()

    plain =
      for {_name, doc} <- docs_on_disk(),
          MapSet.member?(offerable, doc["slug"]),
          not is_map(doc["motif"]),
          do: doc["slug"]

    assert plain == [], "offerable templates with no motif: #{inspect(plain)}"
  end

  test "a template's motif reads back marked as an exemplar's, not the event's own" do
    spec = Templates.motif_for("game-night")

    assert is_map(spec)
    assert Autogenesis.Motif.from_template?(spec),
           "an exemplar's artwork must be marked, or one transient generation " <>
             "failure locks it in as if the event had chosen it"
  end

  test "every occasion shape an offerable template uses has artwork to fall back on" do
    # When generation gives up, MotifRunner reaches for a template of the same
    # shape. A shape with no motif-carrying template is a silent hole: those
    # events go on being plain and nothing says so.
    shapes =
      Templates.corpus()
      |> Enum.filter(&(&1["slug"] in Enum.map(Templates.list_summaries(), fn t -> t["slug"] end)))
      |> Enum.map(& &1["category"])
      |> Enum.uniq()

    empty = Enum.filter(shapes, &(Templates.motifs_for_archetype(&1) == []))

    assert empty == [], "occasion shapes with no artwork to fall back on: #{inspect(empty)}"
  end

  test "every declared section role is one the platform draws" do
    # OCCASION-PLAN §1. An unknown role degrades to inference rather than
    # failing, which is the right runtime behaviour and exactly why it needs
    # a test: a typo in an exemplar would be invisible, and exemplars ride
    # the generation prompt, so the model would learn the typo.
    known = MapSet.new(Autogenesis.SectionRole.roles())

    bad =
      for t <- Templates.corpus(),
          root <- Autogenesis.AstRoots.roots(t["ast"] || %{}),
          node <- List.wrap(root["children"]),
          is_map(node),
          role = node["role"],
          is_binary(role),
          not MapSet.member?(known, role),
          do: {t["slug"], role}

    assert bad == [], "unknown section roles in the corpus: #{inspect(bad)}"
  end

  test "no offerable template uses a component retired from the taught index" do
    # CATALOG-PLAN §1's guard, and it comes BEFORE any retirement.
    #
    # Retiring means the builder stops hearing about a component; it stays in
    # @components so old builds still render, validate and repair. But THREE
    # EXEMPLARS RIDE EVERY GENERATION PROMPT, and these models imitate structure
    # far better than they obey prose. So an offerable template using a retired
    # component shows the model a node whose props it was never given — the
    # worst of both halves, and invisible, because `prompt_inventory_test` only
    # checks that the retired component has no INDEX LINE.
    #
    # The list slipped once already: CATALOG-PLAN's retire set was written from
    # judgement as well as measurement and included Breadcrumbs, which
    # momentum-habits uses. That is the failure this catches.
    retired = MapSet.new(ComponentReference.retired_from_index())
    offerable = Templates.list_summaries() |> Enum.map(& &1["slug"]) |> MapSet.new()

    used =
      for {_name, doc} <- docs_on_disk(),
          MapSet.member?(offerable, doc["slug"]),
          type <- node_types(doc["ast"]),
          MapSet.member?(retired, type),
          uniq: true,
          do: {doc["slug"], type}

    assert used == [],
           "offerable templates using a RETIRED component: #{inspect(used)}. " <>
             "Either rewrite the template onto the component that replaced it, or " <>
             "un-retire the component — a retired component an exemplar still " <>
             "teaches is the worst of both halves."
  end

  test "a clone lands with the shape its template declares" do
    # A gallery clone used to get neither archetype nor lifecycle, and
    # Archetype.for_build/1 falls back to from_lifecycle(nil), which is nil —
    # its own comment names the cost: no expectations, no shape rules, and a
    # desk that suppresses every watcher. Both facts are DECLARED here, so
    # both have to stay declarable.
    bad_cat =
      for {name, doc} <- docs_on_disk(),
          cat = doc["category"],
          not is_nil(cat),
          cat not in Autogenesis.Sandbox.Build.valid_archetypes(),
          do: {name, cat}

    assert bad_cat == [], "templates whose category is not an archetype: #{inspect(bad_cat)}"

    # And a declared lifecycle must be one a template can honestly hold.
    #
    # That used to mean the parameter-free shapes ONLY, on the grounds that a
    # template knows neither a date nor a cadence. The date half is true and
    # permanent — November 20th is wrong the following year. The cadence half
    # never was: the Cadence grammar is date-free by construction
    # (weekly:thu, monthly:15, yearly:10-19 are constants, and
    # next_occurrence/2 projects them from TODAY with no anchor), so a file on
    # disk knows perfectly well that a book club is monthly. While it could not
    # say so, settle_declaration("recurring", nil) knocked every series clone
    # down to `tbd` — "we have not picked a date yet" on a page whose whole
    # point is that it repeats.
    #
    # So: recurring is holdable WITH a cadence, and the cadence is checked
    # here rather than merely allowed.
    bad_lc =
      for {name, doc} <- docs_on_disk(),
          lc = doc["lifecycle"],
          not is_nil(lc),
          not lifecycle_holdable?(lc, doc["lifecycle_param"]),
          do: {name, lc, doc["lifecycle_param"]}

    assert bad_lc == [],
           "templates declaring a lifecycle they cannot honestly hold: #{inspect(bad_lc)}"

    # A param with no recurring to belong to is a typo doing nothing.
    stray =
      for {name, doc} <- docs_on_disk(),
          p = doc["lifecycle_param"],
          not is_nil(p),
          doc["lifecycle"] != "recurring",
          do: {name, doc["lifecycle"], p}

    assert stray == [], "lifecycle_param without recurring: #{inspect(stray)}"
  end

  defp lifecycle_holdable?(lc, _param) when lc in ~w(tbd ongoing), do: true

  defp lifecycle_holdable?("recurring", param),
    do: is_binary(param) and Autogenesis.Cadence.valid?(param)

  defp lifecycle_holdable?(_lc, _param), do: false

  test "the page whose whole job is settling a date says so" do
    # date-poll and reunion lead with a DatePoll; a clone of either that
    # landed unclassified would sit in the rail's dock instead of pinned
    # above today with the other undecided events.
    for slug <- ~w(date-poll reunion) do
      t = Templates.get_by_slug(slug)
      assert t, "#{slug} is missing"
      assert t["lifecycle"] == "tbd", "#{slug} no longer declares its shape"
    end
  end

  test "a template asking for guest names asks for something the platform draws" do
    # GUESTS §1. `guest_names` degrades to "off" on an unknown value rather
    # than failing, so a typo in an exemplar would be silent — and the model
    # would learn the typo. Same argument as the section-role guard.
    bad =
      for {name, doc} <- docs_on_disk(),
          node <- rsvp_nodes(doc["ast"]),
          mode = node["guest_names"],
          not is_nil(mode),
          to_string(mode) not in Autogenesis.Guests.modes(),
          do: {name, mode}

    assert bad == [], "templates declaring an unknown guest_names: #{inspect(bad)}"
  end

  test "a template mirroring the attending roster seeds the key it names" do
    # The platform WRITES guests_target, so the state binding validator gives
    # it a carve-out — which means an unseeded one fails nowhere and mirrors
    # into nothing. The corpus is where that has to be caught.
    missing =
      for {name, doc} <- docs_on_disk(),
          node <- rsvp_nodes(doc["ast"]),
          target = to_string(node["guests_target"] || "") |> String.replace_prefix("$state.", ""),
          target != "",
          not Map.has_key?(Map.get(doc["ast"], "state", %{}), target),
          do: {name, target}

    assert missing == [], "guests_target naming an unseeded key: #{inspect(missing)}"
  end

  # Every Rsvp node in a tree, nested children included.
  defp rsvp_nodes(node) when is_map(node) do
    own = if node["type"] == "Rsvp", do: [node], else: []
    own ++ Enum.flat_map(node, fn {_k, v} -> rsvp_nodes(v) end)
  end

  defp rsvp_nodes(list) when is_list(list), do: Enum.flat_map(list, &rsvp_nodes/1)
  defp rsvp_nodes(_), do: []

  # Every "type" anywhere in a template's tree, screens and nested children
  # included. Deliberately not limited to top-level nodes: a retired component
  # buried three levels down teaches the model just as loudly.
  defp node_types(ast) do
    ast |> collect_types([]) |> Enum.uniq()
  end

  defp collect_types(node, acc) when is_map(node) do
    acc = if is_binary(node["type"]), do: [node["type"] | acc], else: acc
    Enum.reduce(Map.values(node), acc, &collect_types/2)
  end

  defp collect_types(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect_types/2)
  defp collect_types(_other, acc), do: acc

  # SEED-PLAN: REPORT, NEVER STRIP.
  #
  # `SeedStrip` takes the participation it can NAME — a `claims` holder, an
  # `own_field`, the reserved stamps, a row whose own write path stamps
  # `$context.caller_id`. What it cannot name is a list of people the HOST typed
  # in about OTHER people, and the answer to that one is a human's: a heuristic
  # over field names is one wrong guess away from deleting an author's
  # scaffolding, which is the worst failure mode in this codebase.
  #
  # So a hit here is not "delete these rows". It is a choice between two
  # declarations. Either give the list a write path that stamps the caller —
  # which makes it mechanical here AND in every generated page that imitates the
  # exemplar — or declare `demo_rows`, meaning the rows exist for the gallery
  # preview and the platform empties them on the way to a real event.
  #
  # Deliberately scoped to OFFERABLE templates, like the artwork and retired-
  # component guards above: a hidden pre-pivot app is neither cloned from the
  # gallery nor ridden as an exemplar, and for those a demo really is a demo.
  @baked_people []

  test "no offerable template bakes people the platform cannot name" do
    offerable = Templates.list_summaries() |> Enum.map(& &1["slug"]) |> MapSet.new()

    found =
      for {_name, doc} <- docs_on_disk(),
          MapSet.member?(offerable, doc["slug"]),
          doc["slug"] not in @baked_people,
          hit <- SeedStrip.suspects(doc["ast"]),
          do: {doc["slug"], "#{hit.key}.#{hit.field}", hit.sample}

    assert found == [],
           "offerable templates seeding people nothing declares: #{inspect(found)}. " <>
             "Give the list a write path that stamps $context.caller_id, or declare " <>
             "the key in \"demo_rows\" so the preview keeps them and a clone does not."
  end

  # THE NIGHT-OF BOUNDARY IS DECLARED TWICE, on purpose and with a guard.
  # The `agenda` POINTER is what the .ics, the day-before push and the brief
  # read; the Agenda COMPONENT is what the page draws. Neither can see the
  # other (a pointer is platform-only, a component reads state), so the hour
  # is stated in both — exactly like SeatingChart mirroring the claims
  # pointer's two lists. Two spellings of one fact drift, so this pins them.
  test "a template's schedule starts its day at the same hour in both places" do
    disagreements =
      for {_name, doc} <- docs_on_disk(),
          ast = doc["ast"] || %{},
          pointer = boundary_of(ast["agenda"]),
          components = agenda_boundaries(ast),
          Enum.any?(components, &(&1 != pointer)),
          do: {doc["slug"], pointer, components}

    assert disagreements == [],
           "the agenda pointer and its Agenda component disagree about when the " <>
             "day begins: #{inspect(disagreements)}. The page would draw one night " <>
             "and the calendar file would split it."
  end

  defp boundary_of(%{"day_starts_at" => h}) when is_integer(h), do: h
  defp boundary_of(_), do: 0

  defp agenda_boundaries(ast), do: agenda_walk(ast, [])

  defp agenda_walk(%{"type" => "Agenda"} = node, acc) do
    Enum.reduce(node, [boundary_of(node) | acc], fn {_k, v}, a -> agenda_walk(v, a) end)
  end

  defp agenda_walk(node, acc) when is_map(node),
    do: Enum.reduce(node, acc, fn {_k, v}, a -> agenda_walk(v, a) end)

  defp agenda_walk(list, acc) when is_list(list), do: Enum.reduce(list, acc, &agenda_walk/2)
  defp agenda_walk(_other, acc), do: acc

  test "no two templates share a slug" do
    # `get_by_slug/1` is `Enum.find/2`, so a duplicate does not clash: it
    # silently shadows, and the loser is unreachable forever.
    dupes =
      slugs_on_disk()
      |> Enum.frequencies()
      |> Enum.filter(fn {_slug, n} -> n > 1 end)
      |> Enum.map(&elem(&1, 0))

    assert dupes == [], "duplicate slugs: #{inspect(dupes)}"
  end
  # ==================================================================
  # THE GATE MUST NOT BE WIDER OR NARROWER THAN THE GUARD
  # ==================================================================
  # `host_only` arrived Sep 2026 because `$context.is_host` was published as
  # "the right gate for host controls" with no write guard that meant it — so
  # a co-host was shown controls the server refused. The corpus then taught the
  # opposite of the fix: 150 `is_owner` gates and not one `is_host`. After the
  # sweep, the invariant worth keeping is the pairing itself, in both
  # directions: a control gated on the hosting team must not fire an
  # owner-only action, and an action opened to the hosting team must not be
  # hidden behind an owner-only gate.
  test "every host gate is paired with a host guard, and vice versa" do
    mismatches =
      for %{"slug" => slug, "ast" => ast} <- Templates.corpus(),
          actions = (is_map(ast["actions"]) && ast["actions"]) || %{},
          {holder, aid} <- action_holders(ast),
          is_binary(aid),
          not String.starts_with?(aid, "__"),
          gate = "#{holder["visible_when"]} #{holder["hidden_when"]}",
          guards = action_guards(Map.get(actions, aid)),
          msg = pairing_error(gate, guards),
          msg != nil,
          do: "#{slug}: #{aid} #{msg}"

    assert Enum.uniq(mismatches) == [], mismatches |> Enum.uniq() |> Enum.join("\n")
  end

  defp pairing_error(gate, guards) do
    cond do
      String.contains?(gate, "is_host") and "owner_only" in guards ->
        "is gated on the hosting team but its action is owner_only"

      String.contains?(gate, "is_owner") and not String.contains?(gate, "is_host") and
          "host_only" in guards ->
        "is host_only but gated on the owner, so the co-hosts it admits never see it"

      true ->
        nil
    end
  end

  defp action_guards(action) do
    keys = ~w(owner_only host_only own_only)

    collect = fn
      %{} = m, f ->
        found = for k <- keys, Map.get(m, k), do: k
        found ++ Enum.flat_map(Map.values(m), &f.(&1, f))

      l, f when is_list(l) ->
        Enum.flat_map(l, &f.(&1, f))

      _, _ ->
        []
    end

    case action do
      %{} = a -> collect.(a, collect) |> Enum.uniq()
      _ -> []
    end
  end

  defp action_holders(node) do
    walk = fn
      %{} = m, f ->
        own = if is_binary(m["action_id"]), do: [{m, m["action_id"]}], else: []

        rows =
          case m["actions"] do
            l when is_list(l) -> for a <- l, is_map(a), is_binary(a["action_id"]), do: {a, a["action_id"]}
            _ -> []
          end

        own ++ rows ++ Enum.flat_map(Map.values(m), &f.(&1, f))

      l, f when is_list(l) ->
        Enum.flat_map(l, &f.(&1, f))

      _, _ ->
        []
    end

    walk.(node, walk)
  end

  # ── a Poll must be wired to the vote primitive ────────────────────────────
  #
  # The doctrine used to say "your action bumps that option's votes
  # (array_increment_field)", and game-night followed it: the increment has no
  # per-caller guard, so one person tapping twice made the bar read two. Same
  # shape as the claim steal — a write addressed by WHAT rather than by WHO.
  # `vote` keeps one row per person with the voter stamped server-side, so the
  # guarantee is the platform's; this holds the corpus to it.
  test "no template counts a Poll's votes with anything but the vote primitive" do
    bad =
      for {name, doc} <- docs_on_disk(),
          ast = doc["ast"] || %{},
          actions = ast["actions"] || %{},
          node <- poll_nodes(ast),
          action_id = node["action_id"],
          is_binary(action_id),
          not votes?(actions[action_id]) do
        {name, action_id}
      end

    assert bad == [],
           "a Poll wired to something that cannot tell who tapped it: #{inspect(bad)}"
  end

  defp poll_nodes(node) when is_map(node) do
    own = if node["type"] == "Poll", do: [node], else: []
    own ++ Enum.flat_map(Map.values(node), &poll_nodes/1)
  end

  defp poll_nodes(list) when is_list(list), do: Enum.flat_map(list, &poll_nodes/1)
  defp poll_nodes(_), do: []

  # A `vote` anywhere in the action, including inside a sequence or a branch.
  defp votes?(%{"type" => "vote"}), do: true

  defp votes?(%{} = action) do
    (List.wrap(action["steps"]) ++ List.wrap(action["on_true"]) ++ List.wrap(action["on_false"]))
    |> Enum.any?(&votes?/1)
  end

  defp votes?(_), do: false

  # ====================================================================
  # NAV-PLAN §2 — the shell the exemplars teach
  # ====================================================================

  test "no nav item wears the host desk's name" do
    # The platform's own owner surface inside an event is "Run it". Four
    # exemplars used that exact label for a generated manage screen, so a host
    # met two doors with one name and neither was the other.
    bad =
      for %{"slug" => slug, "ast" => ast} <- Templates.corpus(),
          %{"items" => items} <- [ast["nav"] || %{}],
          is_list(items),
          %{"label" => label} <- items,
          String.downcase(String.trim("#{label}")) == "run it",
          do: slug

    assert bad == [], "these nav items are called Run it, which is the desk: #{inspect(bad)}"
  end

  test "no host button or manage header wears the desk's name either" do
    # UX-AUDIT L2: the nav rule above missed the door every shell actually
    # uses — a host-only BUTTON onto a manage screen — and four of the six
    # shells labelled it "Run it", one "Run the event". The desk is "Mimi's
    # Desk" now; a page's own host screen says what it edits.
    desk = ["run it", "run the event", "mimi's desk"]

    bad =
      for %{"slug" => slug, "ast" => ast} <- Templates.corpus(),
          %{"type" => type} = node <- all_nodes(ast["screens"] || %{}),
          type in ["Button", "PageHeader"],
          text <- [node["label"], node["title"]],
          is_binary(text),
          String.downcase(String.trim(text)) in desk,
          do: "#{slug}: #{type} #{inspect(text)}"

    assert bad == [], Enum.join(bad, "\n")
  end

  test "no template nests a Section inside a Section" do
    # Both render an h3 title, so the inner one reads as a sibling of the outer:
    # a heading inside an identical heading, with no hierarchy between them. It
    # is the shape a careless screen FOLD produces, which is why the guard lives
    # beside the fold that produced this corpus.
    bad =
      for %{"slug" => slug, "ast" => ast} <- Templates.corpus(),
          title <- nested_section_titles(ast["screens"] || %{}, false),
          do: "#{slug}: #{title}"

    assert bad == [], Enum.join(bad, "\n")
  end

  test "no copy points at a tab the template does not have" do
    # Wayfinding copy ("claim a course on The table tab") is the tell that a page
    # was split in the first place, and it is the first thing to rot when a
    # screen folds back in. 80 of these strings shipped; every one that named a
    # screen that no longer existed was a page lying to a guest. One of them
    # (expense-splitter's "the Expenses tab") had never been true at all.
    bad =
      for %{"slug" => slug, "ast" => ast} <- Templates.corpus(),
          labels = nav_labels(ast),
          named <- tab_references(ast),
          not MapSet.member?(labels, String.downcase(named)),
          do: "#{slug}: names \"the #{named} tab\""

    assert Enum.uniq(bad) == [], bad |> Enum.uniq() |> Enum.join("\n")
  end

  test "a screen behind a host-only door is not full of owner-only buttons" do
    # NAV-PLAN §2 put the host's room behind a Button gated $context.is_host,
    # which admits the whole hosting team — so an owner_only action on that screen
    # is a co-host walking through the door into buttons that refuse. It is the
    # same mismatch the nav item had (roles:["owner"] admits is_host too), and
    # the existing gate/guard test cannot see it: the gate is on the DOOR, three
    # nodes away from the control. 52 actions across 12 exemplars were this way.
    bad =
      for %{"slug" => slug, "ast" => ast} <- Templates.corpus(),
          screen <- host_door_screens(ast),
          %{} = page <- [ast["screens"][screen]],
          aid <- action_ids(page),
          act = get_in(ast, ["actions", aid]),
          is_map(act),
          act["owner_only"] == true,
          do: "#{slug}: #{screen}/#{aid} is owner_only behind a host-only door"

    assert Enum.uniq(bad) == [], bad |> Enum.uniq() |> Enum.join("\n")
  end

  # Screens reached by a control gated on the hosting team.
  defp host_door_screens(ast) do
    actions = ast["actions"] || %{}

    for node <- all_nodes(ast["screens"] || %{}),
        String.contains?("#{node["visible_when"]}", "is_host"),
        target =
          node["navigate_to"] ||
            get_in(actions, [to_string(node["action_id"] || ""), "screen"]),
        is_binary(target),
        is_map(ast["screens"][target]),
        uniq: true,
        do: target
  end

  defp action_ids(node) when is_map(node) do
    own = if is_binary(node["action_id"]), do: [node["action_id"]], else: []

    row =
      for a <- List.wrap(node["actions"]), is_map(a), is_binary(a["action_id"]), do: a["action_id"]

    own ++ row ++ Enum.flat_map(Map.values(node), &action_ids/1)
  end

  defp action_ids(list) when is_list(list), do: Enum.flat_map(list, &action_ids/1)
  defp action_ids(_), do: []

  defp all_nodes(node) when is_map(node),
    do: [node | Enum.flat_map(Map.values(node), &all_nodes/1)]

  defp all_nodes(list) when is_list(list), do: Enum.flat_map(list, &all_nodes/1)
  defp all_nodes(_), do: []

  defp nav_labels(ast) do
    case ast["nav"] do
      %{"items" => items} when is_list(items) ->
        items
        |> Enum.map(&String.downcase(String.trim("#{&1["label"]}")))
        |> MapSet.new()

      _ ->
        MapSet.new()
    end
  end

  # "... on the Crew tab ..." -> ["Crew"]. Capitalised only: a lower-case "tab"
  # is prose about a bar tab (oops-exchange, bar-crawl) rather than a reference.
  defp tab_references(ast) do
    ~r/\bthe ([A-Z][^.!?"]{0,24}?) tab\b/
    |> Regex.scan(Jason.encode!(ast))
    |> Enum.map(fn [_, name] -> String.trim(name) end)
  end

  defp nested_section_titles(node, inside?) when is_map(node) do
    section? = node["type"] == "Section"
    own = if section? and inside?, do: ["#{node["title"]}"], else: []

    own ++ Enum.flat_map(Map.values(node), &nested_section_titles(&1, inside? or section?))
  end

  defp nested_section_titles(list, inside?) when is_list(list),
    do: Enum.flat_map(list, &nested_section_titles(&1, inside?))

  defp nested_section_titles(_, _), do: []
end
