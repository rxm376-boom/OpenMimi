defmodule Autogenesis.SeedStrip do
  @moduledoc """
  SEED-PLAN — a template's baked rows are a DEMO, and a clone is somebody's
  event. This pass is what separates the two.

  Pre-pivot a clone WAS a demo: you cloned `pipeline-crm` to find out what the
  app did, the fake deals taught you the shape, and the one person who ever saw
  them knew they were fake and deleted them. Post-pivot a clone is THE EVENT,
  made minutes before it is shared — so guests see the baked rows, cannot tell
  mock from real, and the host's first minute goes on deleting strangers
  instead of on the thing they opened the app to organise. `move-day` is the
  case that proves it: all eight of its jobs ship claimed, by five people who
  do not exist, so the single thing that page is for reads as already solved.

  Nobody chose that. The preview and the clone are one artifact, so one seed
  map has been serving two jobs with opposite requirements:

      THE PREVIEW   "will this work for my thing?" The host is deciding, so the
                    page has to look IN USE — a job someone took, a grid with
                    four people on it. This is the one place fake people earn
                    their keep.
      THE CLONE     "this is my event now." Skeleton full, participation empty.

  So the preview stays the demo, the clone becomes the event, and the platform
  strips participation on the way between them. `preview_template` renders a
  template through `Vibes.expand_ast` alone and never comes here;
  `Templates.materialize_ast` and `AI.finalize_ast` both run
  `AstRepair.repair_all`, which is where this sits. Generated pages are
  stripped for the same reason exemplars stay lively: a model imitating a
  lively exemplar seeds `claimed_by: "sam"` into a fresh build, and nothing
  clones a generated build, so a clone-only strip would let the defect in
  through the front door.

  ## THE LINE: SKELETON vs PARTICIPATION

  SKELETON is the jobs, the slots, the packing list, the questions, the agenda,
  a target number. It is the entire value of a template and it clones FULL.
  PARTICIPATION is who, how many, claimed by whom, answers, scores — the
  platform's to own, the thing the guests are for, and a baked version is a lie
  the host has to clean up under time pressure. A person's NAME is never
  skeleton: the host's people are the one thing a template cannot know.

  Empty is not an apology here. Pre-pivot it meant "you haven't set this up
  yet"; post-pivot it means "your people haven't answered yet", which is the
  exact thing the host is about to fix by hitting share.

  ## WHAT IT ACTS ON, AND WHY NONE OF IT IS A GUESS

  Every rule is a DECLARATION the page already makes. "Does this list contain
  people" is a guess, and a wrong guess silently deletes an author's
  scaffolding, which is the worst failure mode in this codebase.

    * BLANK — the `claims` pointer's `holder` and `holder_key` on its source
      rows. The job is skeleton; who took it is not.
    * BLANK — a declared `own_field` (ARRAY IDENTITY, Sep 2026), and the
      reserved `created_by` / `member_key` stamps, which the server writes on
      every real row and which are therefore fake by construction in a seed.
    * BLANK — a field an UPDATE stamps with `$context.caller_id`. Same evidence
      `ClaimsRepair` uses to find the identity field, read one step earlier.
    * DROP — the rows of an AUTHORED list: one whose own write path CREATES
      rows stamped with the caller (`array_add` / `array_push` / `array_upsert`
      writing `$context.caller_id` or `$context.caller_name` into a field, or
      upserting ON the caller's id). Such a row exists only because a person
      did something, so it is participation in its entirety.
    * EMPTY — a quota pointer's fills list, for that same reason.
    * EMPTY — `demo_rows`: a top-level list of state keys whose seed rows exist
      to make the PREVIEW read. It is the one case nothing can infer, because
      the rows are people the HOST types in about OTHER people —
      `match-day`'s seventeen-name squad is added by an owner-only action that
      stamps nobody, and no amount of looking at it says "these are demo".

  WHY BLANK AND DROP ARE DIFFERENT, and it is not a matter of degree:
  `leaving-do` declares `own_field: "claimed_by"` on its JOBS. Dropping every
  row that names a person would delete the jobs themselves — skeleton, gone,
  silently, on the template that exists to demonstrate per-person commitments.
  A row a person CREATES is theirs; a field a person SETS on a row that was
  already there is not the row.

  ## SAFE WITH THE VALIDATORS BY CONSTRUCTION

  `FilterIntegrityValidator` only enforces on a NON-EMPTY baked array, so a
  list this empties is skipped rather than newly failing. And the `value_source`
  MAP that is this pass's evidence for a drop is exactly what proves to
  `ScalarRowValidator` that the list holds rows — the shape that bit
  `band-practice` (an empty seed written from `$action_payload`) is one this
  pass cannot produce.

  Idempotent: a blanked field is already "", a dropped row is gone, an emptied
  list is `[]`. No host's data is reachable from here — `repair_all` sees the
  AST, whose "state" is the SEED, while a live build's rows are in the Store
  and `Builds.load_state` lets live state win the merge.

  ## WHAT IT NEVER DOES

  It never reads a field NAME, or a value that looks like a person. That is
  `suspects/1`, which REPORTS and never touches anything: the corpus test reads
  it, so the next template that bakes fifteen names is caught by a human rather
  than by a heuristic with a delete button.
  """

  require Logger

  alias Autogenesis.Claims

  # Row-CREATING ops. A caller stamp here means the ROW is a person's.
  @create_ops ~w(array_add array_push array_upsert)

  # Row-UPDATING ops. A caller stamp here means the FIELD is a person's, and
  # the row underneath it is skeleton that was already there.
  @update_ops ~w(array_update array_set_field array_toggle_field array_apply_field)

  # Maps whose keys are FIELDS and whose values are what gets written.
  @payload_keys ~w(value_source update_payload merge_payload defaults)

  @caller_refs ["$context.caller_id", "$context.caller_name"]

  # Server-written on every real row.
  @reserved_stamps ~w(created_by member_key)

  # ---------------------------------------------------------------- the pass

  @doc """
  Blank, drop and empty the participation in an AST's seed rows. Everything
  else is left exactly as authored.
  """
  def repair(%{"state" => state} = ast) when is_map(state) do
    plan = plan(ast)
    report(ast, plan)
    Map.put(ast, "state", apply_plan(state, plan))
  end

  def repair(ast), do: ast

  @doc """
  What the strip would do, without doing it:

      %{blank: %{key => [field]}, drop: %{key => [field]}, empty: [key]}

  Public because it is the honest thing to test — the rules are the feature,
  the mutation is bookkeeping — and because it is the only way to read back
  what a page has declared about its own rows.
  """
  def plan(%{} = ast) do
    state = map_or_empty(Map.get(ast, "state"))
    steps = ast |> Map.get("actions") |> all_steps()

    empty =
      (fills_lists(ast, state) ++ demo_rows(ast, state))
      |> Enum.uniq()

    drop = collect(steps, @create_ops, :create, state)

    blank =
      %{}
      |> merge(claims_blanks(ast, state))
      |> merge(own_field_blanks(steps, state))
      |> merge(reserved_blanks(state))
      |> merge(collect(steps, @update_ops, :update, state))

    # Precedence, widest first: a list that goes away entirely has nothing to
    # drop from, and a row that goes has no field left to blank.
    drop = Map.drop(drop, empty)
    blank = blank |> Map.drop(empty) |> Map.drop(Map.keys(drop))

    %{blank: sorted(blank), drop: sorted(drop), empty: Enum.sort(empty)}
  end

  def plan(_), do: %{blank: %{}, drop: %{}, empty: []}

  # --------------------------------------------------------------- the rules

  # The `claims` pointer, read exactly as the platform reads it everywhere
  # else. `holder_key` is dropped with the shape it belongs to, so a quota
  # pointer contributes nothing here — its fills list is handled below.
  # Every declared list (DAYS-AND-SLOTS-PLAN §B7).
  defp claims_blanks(ast, state) do
    ast
    |> Claims.declared_specs()
    |> Enum.reduce(%{}, fn
      %{holder: holder, source: source} = spec, acc when is_binary(holder) ->
        fields = Enum.filter([holder, spec.holder_key], &is_binary/1)
        if rows?(Map.get(state, source)), do: Map.merge(acc, one(source, fields)), else: acc

      _, acc ->
        acc
    end)
  end

  # A quota fills list is participation in its entirety: every row on it exists
  # because somebody said they were bringing something.
  defp fills_lists(ast, state) do
    ast
    |> Claims.declared_specs()
    |> Enum.flat_map(fn
      %{via: %{source: source}} when is_binary(source) ->
        if is_list(Map.get(state, source)), do: [source], else: []

      _ ->
        []
    end)
  end

  # The declared escape hatch, for the rows nothing can infer. Only a key that
  # names a seeded list counts — a name that matches nothing is a typo, and
  # emptying "whatever this turns out to be later" is not a contract.
  defp demo_rows(ast, state) do
    case Map.get(ast, "demo_rows") do
      keys when is_list(keys) ->
        Enum.filter(keys, &(is_binary(&1) and is_list(Map.get(state, &1))))

      _ ->
        []
    end
  end

  # `own_only` names the author column on the list it guards: `own_field` when
  # it is declared, "created_by" when the control leans on the stamp.
  defp own_field_blanks(steps, state) do
    Enum.reduce(steps, %{}, fn step, acc ->
      target = Map.get(step, "target")

      if truthy?(Map.get(step, "own_only")) and is_binary(target) and rows?(Map.get(state, target)) do
        field = if is_binary(Map.get(step, "own_field")), do: step["own_field"], else: "created_by"
        merge(acc, one(target, [field]))
      else
        acc
      end
    end)
  end

  # No evidence needed: nothing but the server writes these.
  defp reserved_blanks(state) do
    Enum.reduce(state, %{}, fn {key, rows}, acc ->
      if rows?(rows) do
        present = Enum.filter(@reserved_stamps, fn f -> Enum.any?(rows, &filled?(Map.get(&1, f))) end)
        if present == [], do: acc, else: merge(acc, one(key, present))
      else
        acc
      end
    end)
  end

  # Every map anywhere under "actions". Deliberately not `steps_of/1`'s shallow
  # read of a sequence: the write that matters is often nested inside a
  # `conditional`'s branch (buddy-workout-tracker logs FOR a buddy or for
  # yourself), and a walker that only sees the top level would read the list as
  # having no author at all.
  defp all_steps(map) when is_map(map),
    do: [map | map |> Map.values() |> Enum.flat_map(&all_steps/1)]

  defp all_steps(list) when is_list(list), do: Enum.flat_map(list, &all_steps/1)
  defp all_steps(_), do: []

  defp collect(steps, ops, kind, state) do
    Enum.reduce(steps, %{}, fn step, acc ->
      target = Map.get(step, "target")

      if Map.get(step, "type") in ops and is_binary(target) and rows?(Map.get(state, target)) do
        case caller_fields(step, kind) do
          [] -> acc
          fields -> merge(acc, one(target, fields))
        end
      else
        acc
      end
    end)
  end

  # The fields THIS step writes the caller into.
  #
  # The address is evidence only on a CREATE: upserting ON `$context.caller_id`
  # means the row being made is the caller's own. On an UPDATE the same match
  # says WHICH row, not whose — reading it as a stamp there would blank the id
  # of a row the caller merely touched.
  defp caller_fields(step, kind) do
    written =
      @payload_keys
      |> Enum.flat_map(fn key -> stamped(Map.get(step, key)) end)
      |> Enum.concat(field_value(step))

    address = if kind == :create, do: stamped(Map.get(step, "match")) ++ match_key(step), else: []

    Enum.uniq(written ++ address)
  end

  defp field_value(%{"field" => field, "value" => value}) when is_binary(field) do
    if caller?(value), do: [field], else: []
  end

  defp field_value(_), do: []

  defp match_key(%{"match_key" => key, "match_value" => value}) when is_binary(key) do
    if caller?(value), do: [key], else: []
  end

  defp match_key(_), do: []

  defp stamped(map) when is_map(map),
    do: for({field, value} <- map, is_binary(field), caller?(value), do: field)

  defp stamped(_), do: []

  defp caller?(value) when is_binary(value), do: String.trim(value) in @caller_refs
  defp caller?(_), do: false

  # --------------------------------------------------------------- the report

  @doc """
  Seed rows that LOOK like people and that no declaration names — the ones this
  pass deliberately will not touch.

  Reports `[%{key:, field:, sample:}]`. A hit is not a defect on its own: the
  answer is either a write path that stamps the caller (which makes it
  mechanical, here and for every generated page that imitates it) or a
  `demo_rows` declaration saying the rows are there for the preview. Both are
  decisions for a person, which is why this returns them instead of acting.
  """
  def suspects(%{} = ast), do: suspects_in(ast, plan(ast))
  def suspects(_), do: []

  defp suspects_in(%{} = ast, %{blank: blank, drop: drop, empty: empty}) do
    state = map_or_empty(Map.get(ast, "state"))
    gone = MapSet.new(empty ++ Map.keys(drop))

    for {key, rows} <- state,
        rows?(rows),
        not MapSet.member?(gone, key),
        field <- person_fields(key, rows) -- Map.get(blank, key, []),
        sample = sample_of(rows, field),
        sample != nil do
      %{key: key, field: field, sample: sample}
    end
    |> Enum.sort_by(&{&1.key, &1.field})
  end

  # A field is person-shaped by its NAME (`who`, `paid_by`, `user_name`), or by
  # sitting on a list whose KEY is a group of people. Both are guesses, which
  # is the whole reason this reports rather than strips.
  @person_fields ~w(who person holder claimer assignee presenter borrower attendee
                    driver rider guest author volunteer)
  @person_suffixes ~w(_by _by_name)
  @people_lists ~w(squad roster arrivals guests attendees members players team crew
                   volunteers drivers riders people staff lineup)
  @name_fields ~w(name who person)

  defp person_fields(key, rows) do
    fields = rows |> Enum.flat_map(&Map.keys(map_or_empty(&1))) |> Enum.uniq() |> Enum.sort()

    Enum.filter(fields, fn field ->
      is_binary(field) and
        (field in @person_fields or
           Enum.any?(@person_suffixes, &String.ends_with?(field, &1)) or
           (key in @people_lists and field in @name_fields))
    end)
  end

  defp sample_of(rows, field) do
    Enum.find_value(rows, fn row ->
      value = Map.get(map_or_empty(row), field)
      if filled?(value) and is_binary(value), do: value, else: nil
    end)
  end

  # One line, on the way past. A generated page has no reviewer and no linter,
  # so this is the only place a baked stranger can announce itself.
  defp report(ast, plan) do
    case suspects_in(ast, plan) do
      [] ->
        :ok

      found ->
        Logger.warning(
          "SeedStrip: seed rows naming people that no declaration covers: " <>
            Enum.map_join(found, ", ", &"#{&1.key}.#{&1.field}")
        )
    end
  rescue
    _ -> :ok
  end

  # ------------------------------------------------------------------- apply

  defp apply_plan(state, %{blank: blank, drop: drop, empty: empty}) do
    state
    |> empty_lists(empty)
    |> drop_rows(drop)
    |> blank_fields(blank)
  end

  defp empty_lists(state, keys) do
    Enum.reduce(keys, state, fn key, acc ->
      if is_list(Map.get(acc, key)), do: Map.put(acc, key, []), else: acc
    end)
  end

  defp drop_rows(state, drop) do
    Enum.reduce(drop, state, fn {key, fields}, acc ->
      case Map.get(acc, key) do
        rows when is_list(rows) ->
          Map.put(acc, key, Enum.reject(rows, &authored?(&1, fields)))

        _ ->
          acc
      end
    end)
  end

  defp blank_fields(state, blank) do
    Enum.reduce(blank, state, fn {key, fields}, acc ->
      case Map.get(acc, key) do
        rows when is_list(rows) ->
          Map.put(acc, key, Enum.map(rows, &blank_row(&1, fields)))

        _ ->
          acc
      end
    end)
  end

  defp blank_row(row, fields) when is_map(row) do
    Enum.reduce(fields, row, fn field, acc ->
      if filled?(Map.get(acc, field)), do: Map.put(acc, field, ""), else: acc
    end)
  end

  defp blank_row(row, _fields), do: row

  defp authored?(row, fields) when is_map(row),
    do: Enum.any?(fields, &filled?(Map.get(row, &1)))

  defp authored?(_row, _fields), do: false

  # ------------------------------------------------------------------ shared

  defp rows?([_ | _] = rows), do: Enum.any?(rows, &is_map/1)
  defp rows?(_), do: false

  defp filled?(value) when is_binary(value), do: String.trim(value) != ""
  defp filled?(nil), do: false
  defp filled?([]), do: false
  defp filled?(%{} = map), do: map_size(map) > 0
  defp filled?(_), do: true

  defp truthy?(true), do: true
  defp truthy?("true"), do: true
  defp truthy?(_), do: false

  defp one(key, fields) do
    case Enum.uniq(Enum.filter(fields, &(is_binary(&1) and &1 != ""))) do
      [] -> %{}
      fields -> %{key => MapSet.new(fields)}
    end
  end

  defp merge(left, right),
    do: Map.merge(left, right, fn _key, a, b -> MapSet.union(a, b) end)

  defp sorted(map), do: Map.new(map, fn {key, fields} -> {key, Enum.sort(fields)} end)

  defp map_or_empty(map) when is_map(map), do: map
  defp map_or_empty(_), do: %{}
end
