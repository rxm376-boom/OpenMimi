defmodule Autogenesis.PopulationCoherenceValidator do
  @moduledoc """
  Two ways an app ships with populations that cannot add up, both of which
  render perfectly and are only discoverable by using the app with more than
  one person.

  ## 1. THE ORPHANED ROSTER

  An app keeps a list of PEOPLE it tracks — students, kids, players, tenants —
  and separately records events about them. If the event rows never carry a key
  back to the roster, the two are unrelated tables that merely look related.
  The roster renders, the events render, and every per-person view is a lie.

  This is the residue of a HALF-APPLIED FIX. StateBindingValidator already
  catches the sharper version (an event stamped `$context.caller_id` against a
  roster whose ids are generated) and offers an either/or:

    * stamp the tracked person — `"student_id":"$local.active_player_id"`,
      picked in a Select (right when everyone shares ONE device), or
    * drop the roster entirely and let each row be created by the person it
      belongs to, keyed on the caller.

  A shipped build took the second option's STAMP and kept the first option's
  ROSTER. The result: a teacher could add students all day while every log was
  credited to whoever held the phone, and the leaderboard could never hold more
  than one row. Nothing failed, because nothing was inconsistent — the roster
  was simply not connected to anything.

  Neither purpose-built guard fires on this. LocalPlayerValidator requires the
  app to reference `$local.active_player_id`, which this AST no longer did;
  SubjectModelValidator requires records tagged `"kind":"subject"`, which these
  never were. Both catch a HALF-CORRECT model. This catches a DISCONNECTED one,
  which needs no marker at all — only the absence of a join.

  ## 2. THE GLOBAL CLAIM ON A PER-PERSON LOG

  `"unique_by":"<field>"` on an insert is a GLOBAL claim: ActionExecutor's
  `unique_conflict?/3` scans every row in the collection, not the caller's. That
  is exactly right for a scarce thing — one person per shift, per seat, per gift
  — and exactly wrong for progress, where every person is expected to do the
  same thing once.

  The same build used `"unique_by":"book_id"` on a class reading log, so the
  first student to log a book locked it for all 25. Combined with the orphaned
  roster it capped the entire app at seven rows.

  The contradiction is decidable: if the collection is ALSO aggregated
  per-person (a leaderboard grouping it by a person field), then a global claim
  on a non-person field means at most one person can ever score per thing — the
  aggregation and the constraint cannot both be intended.

  DELIBERATELY CONSERVATIVE, like the rest of the battery: both checks require
  positive evidence of the contradiction (a people-shaped roster with zero
  joins; a global claim under a live per-person rollup) and stay silent
  otherwise. Neither can reject a working app.
  """

  # Roster keys are named for people. A collection called "books" or "shifts"
  # is inventory, not a population.
  @people_names ~w(students student players player members member kids kid
                   children participants participant people persons attendees
                   attendee riders rider guests guest roster team staff
                   employees employee tenants tenant patients patient
                   subjects subject readers reader contestants contestant)

  # Inserts — the write side, where a record's person key gets stamped.
  @insert_types ~w(collection_insert collection_upsert array_push array_add)

  # Written by the SERVER on every collection insert/upsert, so they carry the
  # caller identity without ever appearing in the AST.
  @server_stamped ~w(created_by)

  # Fields that hold a PERSON's opaque id. Grouping a rollup by one of these
  # means the group's label IS that id — a number on screen where a name
  # belongs. (Thing-ids — post_id, poll_id, run_id — are deliberately absent:
  # grouping by those to COUNT per thing is correct and common.)
  @person_id_fields ~w(created_by user_id caller_id owner_id author_id
                       player_id student_id member_id participant_id
                       reader_id kid_id child_id)

  # Person-ish grouping keys — the read side of a per-person rollup.
  @person_group ~w(student_id student_name student player_id player_name player
                   member_id member_name member name user_id owner participant
                   participant_id participant_name reader reader_id reader_name)

  def validate(ast) when is_map(ast) do
    case Enum.uniq(orphaned_rosters(ast) ++ global_claims(ast) ++ opaque_person_labels(ast)) do
      [] -> :ok
      errors -> {:error, errors}
    end
  end

  def validate(_), do: :ok

  # ====================================================================
  # 1. ORPHANED ROSTER
  # ====================================================================
  # DO NOT ask "does a field named <roster>_id exist" — real apps join on
  # SEMANTIC names ("assigned_to" on a chore chart, "paid_by" on an expense
  # split, "giver"/"receiver" on a gift exchange), and an early draft of this
  # check rejected six shipped templates for exactly that reason.
  #
  # Ask the contradiction directly instead: the app maintains a roster of
  # people, AND its per-person rollup groups a DIFFERENT collection by a field
  # that some insert stamps from `$context.caller_*`. That says in one breath
  # "these are the people" and "but I am counting whoever is holding the
  # phone". A rollup over the roster itself, or grouped by a field carrying
  # roster values, is a correctly-wired app and stays silent.
  defp orphaned_rosters(ast) do
    state = Map.get(ast, "state") || %{}

    rosters =
      state
      |> Map.keys()
      |> Enum.filter(fn k ->
        is_binary(k) and String.downcase(k) in @people_names and is_list(Map.get(state, k)) and
          written?(ast, k)
      end)

    if rosters == [] do
      []
    else
      ast
      |> Map.get("derived_keys", %{})
      |> Enum.flat_map(fn
        {_name, %{} = d} ->
          key = d["key"] || d["group_by"] || d["group_key"]
          source = d["source"]

          with true <- is_binary(key) and is_binary(source),
               # RESOLVE THE DERIVED CHAIN FIRST. A rollup rarely sources a raw
               # collection — the regenerated build grouped
               # "logs_with_points", two array_lookup_field hops away from
               # "logs". Asking about caller stamps on the derived name finds
               # no inserts and silently passes, which is how this check missed
               # the very build it was written for.
               collection <- root_collection(ast, String.replace_prefix(source, "$state.", "")),
               # A rollup over the roster itself is the correct shape.
               false <- collection in rosters,
               true <- MapSet.member?(caller_stamped_fields(ast, collection), key) do
            [roster_error(rosters, collection, key)]
          else
            _ -> []
          end

        _ ->
          []
      end)
    end
  end

  # Fields on records inserted into `collection` whose value is the caller.
  #
  # TWO WAYS IN, and missing the second one made the first version of this check
  # useless. An EXPLICIT stamp is visible in the AST
  # ("student_name":"$context.caller_name"). An IMPLICIT one is not: every
  # collection_insert / collection_upsert has "created_by" written
  # server-authoritatively by the executor (action_executor.ex — `Map.put(r,
  # "created_by", caller)`), so a build can group its leaderboard by
  # "created_by" while its value_source mentions only {"book_id": …}. The
  # regenerated build did exactly that and sailed past the explicit-only check.
  # If a collection is inserted into at all, created_by is caller-stamped.
  defp caller_stamped_fields(ast, collection) do
    inserts = collect_inserts_into(ast, collection, [])

    explicit =
      Enum.flat_map(inserts, fn vs ->
        for {k, v} <- vs, is_binary(v), String.starts_with?(v, "$context.caller"), do: k
      end)

    implicit = if inserts == [], do: [], else: @server_stamped

    MapSet.new(explicit ++ implicit)
  end

  defp collect_inserts_into(%{} = node, collection, acc) do
    acc =
      with type when type in @insert_types <- node["type"],
           coll when is_binary(coll) <- node["collection"] || node["target"],
           true <- String.replace_prefix(coll, "$state.", "") == collection,
           %{} = vs <- node["value_source"] do
        [vs | acc]
      else
        _ -> acc
      end

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_inserts_into(v, collection, a) end)
  end

  defp collect_inserts_into(list, collection, acc) when is_list(list),
    do: Enum.reduce(list, acc, fn item, a -> collect_inserts_into(item, collection, a) end)

  defp collect_inserts_into(_other, _collection, acc), do: acc

  defp roster_error(rosters, collection, key) do
    roster = List.first(rosters)

    "\"#{roster}\" is a roster of PEOPLE this app maintains, but the per-person rollup over " <>
      "\"#{collection}\" groups by \"#{key}\" — a field stamped from $context.caller_*, i.e. " <>
      "whoever is holding the phone. Those are two different populations, so the roster is " <>
      "connected to nothing: adding a person changes no total, and the standings can only ever " <>
      "contain people who each opened the app on their own device (on one shared device, " <>
      "exactly one row, forever). This is what a HALF-APPLIED fix looks like — one model's " <>
      "stamp kept alongside the other model's roster. Pick ONE and carry it all the way " <>
      "through. (a) EVERYONE SHARES ONE DEVICE — a classroom, a family chart, game night: KEEP " <>
      "the roster, add a Select bound to \"$local.active_player_id\" so the user says who is " <>
      "acting, and stamp THAT onto each record (\"#{key}\":\"$local.active_player_id\") instead " <>
      "of the caller. (b) EACH PERSON OPENS THE APP THEMSELVES: DELETE the roster along with " <>
      "its add/remove actions and its list — membership is a platform mechanism, not app data — " <>
      "and keep the caller stamp. Ask which one the prompt describes: if the people being " <>
      "tracked are children, students or guests, they are almost never account holders, so it " <>
      "is (a)."
  end

  # Follow a derived key's `source` back to the underlying collection. Guarded
  # against a cycle by tracking what has been visited.
  defp root_collection(ast, name), do: root_collection(ast, name, MapSet.new())

  defp root_collection(ast, name, seen) do
    derived = Map.get(ast, "derived_keys", %{})

    with false <- MapSet.member?(seen, name),
         %{} = d <- Map.get(derived, name),
         source when is_binary(source) <- d["source"] do
      root_collection(ast, String.replace_prefix(source, "$state.", ""), MapSet.put(seen, name))
    else
      _ -> name
    end
  end

  # Does any action write to this state key?
  defp written?(ast, key) do
    ast
    |> Map.get("actions", %{})
    |> Jason.encode!()
    |> String.contains?("\"#{key}\"")
  end

  # ====================================================================
  # 2. GLOBAL CLAIM UNDER A PER-PERSON ROLLUP
  # ====================================================================
  defp global_claims(ast) do
    rollups = per_person_rollups(ast)

    ast
    |> collect_unique_inserts([])
    |> Enum.uniq()
    |> Enum.filter(fn {collection, field} ->
      # The claim is on a NON-person field (a thing), while the same collection
      # is rolled up per person. Both cannot be intended.
      not person_field?(field) and Map.has_key?(rollups, collection)
    end)
    |> Enum.map(fn {collection, field} ->
      group = Map.get(rollups, collection)

      "\"unique_by\":\"#{field}\" on an insert into \"#{collection}\" is a GLOBAL claim — the " <>
        "executor scans EVERY row in the collection, not the caller's — so the first person to " <>
        "record a given #{field} locks it for everyone, and the next person is refused. But " <>
        "\"#{collection}\" is also rolled up per person (grouped by \"#{group}\"), which only " <>
        "makes sense if each person records the same #{field} themselves. Both cannot be true: " <>
        "as written, at most ONE person can ever score per #{field}, and a class of thirty " <>
        "produces a handful of rows. If this really is a scarce thing (one claim per shift, " <>
        "seat, or gift) then the per-person rollup is wrong. If it is PROGRESS (each person " <>
        "reads each book, completes each task), the constraint is one row per PERSON per THING " <>
        "— drop \"unique_by\" and use the compound form on a collection_upsert: " <>
        "\"match\":{\"#{field}\":\"...\",\"#{group}\":\"...\"}, which matches on both and so " <>
        "edits that person's own row instead of blocking everyone else's."
    end)
  end

  defp person_field?(field) do
    is_binary(field) and String.downcase(field) in @person_group
  end

  # collection => the person key it is grouped by, for any per-person rollup.
  defp per_person_rollups(ast) do
    ast
    |> Map.get("derived_keys", %{})
    |> Enum.reduce(%{}, fn
      {_k, %{} = d}, acc ->
        key = d["key"] || d["group_by"] || d["group_key"]
        source = d["source"]

        if is_binary(key) and is_binary(source) and person_field?(key) do
          # Same chain resolution as the roster check: a rollup usually groups
          # an enriched derivation, while unique_by names the raw collection.
          Map.put(acc, root_collection(ast, String.replace_prefix(source, "$state.", "")), key)
        else
          acc
        end

      _, acc ->
        acc
    end)
  end

  defp collect_unique_inserts(%{} = node, acc) do
    acc =
      case {node["type"], node["unique_by"]} do
        {t, f}
        when is_binary(f) and t in ["collection_insert", "array_push", "array_add"] ->
          coll = node["collection"] || node["target"]
          if is_binary(coll), do: [{String.replace_prefix(coll, "$state.", ""), f} | acc], else: acc

        _ ->
          acc
      end

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_unique_inserts(v, a) end)
  end

  defp collect_unique_inserts(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_unique_inserts/2)

  defp collect_unique_inserts(_other, acc), do: acc

  # ====================================================================
  # 3. AN OPAQUE ID WHERE A NAME BELONGS
  #
  # array_group_agg / array_group_count emit rows of {label, value}, where
  # `label` IS the grouped value. Group by a PERSON's id and the label is that
  # id — so a Leaderboard, whose whole job is showing people, renders "6" and
  # "41" instead of names. (Its `_firstField(r, ['name','title','label',…])`
  # finds `label` and prints it verbatim.) A StatCard reading `.label` off the
  # top row does the same.
  #
  # Grouping by a THING's id to count per thing is correct and stays silent —
  # six shipped templates do it (votes per poll, reactions per post, RSVPs per
  # run) and never display the id.
  # ====================================================================
  defp opaque_person_labels(ast) do
    derived = Map.get(ast, "derived_keys", %{})
    json = Jason.encode!(ast)

    derived
    |> Enum.filter(fn
      {_name, %{} = d} ->
        d["from"] in ["array_group_agg", "array_group_count"] and
          is_binary(d["key"]) and String.downcase(d["key"]) in @person_id_fields

      _ ->
        false
    end)
    # Only when the result actually reaches a person-rendering surface — a
    # Leaderboard, directly or through a sort/top-n chain off it.
    |> Enum.filter(fn {name, _d} -> rendered_as_people?(derived, json, name) end)
    |> Enum.map(fn {name, d} ->
      key = d["key"]

      "\"#{name}\" groups by \"#{key}\", which holds a person's opaque ID, and the result is " <>
        "rendered as people. A grouped derivation emits rows of {label, value} where `label` IS " <>
        "the grouped value — so the Leaderboard prints the raw id (\"6\", \"41\") where every " <>
        "viewer expects a name, and the person looking at it cannot tell who is winning. " <>
        "#{created_by_note(key)}Denormalize the NAME onto the rows first, then group by that: " <>
        "chain {\"from\":\"array_lookup_field\",\"source\":\"<rows>\",\"lookup_source\":" <>
        "\"<people>\",\"lookup_key\":\"id\",\"source_key\":\"#{key}\",\"bring\":\"name\"," <>
        "\"as\":\"person_name\"} and set this derivation's \"key\" to \"person_name\". If the " <>
        "people are platform members rather than app records, stamp the display name onto each " <>
        "row at write time ($context.caller_name alongside the id) and group by that — keep the " <>
        "id on the row too, so two people sharing a name never merge."
    end)
  end

  defp created_by_note("created_by"),
    do:
      "\"created_by\" is written by the server on every insert and holds the caller's numeric " <>
        "account id — it is an identity key, never a display value. "

  defp created_by_note(_), do: ""

  # Does this derived key (or something derived from it) feed a Leaderboard?
  defp rendered_as_people?(derived, json, name) do
    names = expand_chain(derived, MapSet.new([name]))

    Enum.any?(names, fn n ->
      String.contains?(json, "\"data_source\":\"$state.#{n}\"") or
        String.contains?(json, "\"source\":\"$state.#{n}\"")
    end) and String.contains?(json, "\"Leaderboard\"")
  end

  # Follow derivations that source the given keys (sort/top_n/first chains).
  defp expand_chain(derived, acc) do
    next =
      derived
      |> Enum.reduce(acc, fn
        {name, %{} = d}, a ->
          src = d["source"]

          if is_binary(src) and MapSet.member?(a, String.replace_prefix(src, "$state.", "")) do
            MapSet.put(a, name)
          else
            a
          end

        _, a ->
          a
      end)

    if MapSet.equal?(next, acc), do: acc, else: expand_chain(derived, next)
  end
end
