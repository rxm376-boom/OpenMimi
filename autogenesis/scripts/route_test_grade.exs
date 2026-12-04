# Usage: mix run scripts/route_test_grade.exs [3]   (3 → tmp/route-3/)
#
# Grades tmp/route/answers-*.json (agents standing in for the evolve intake,
# see scripts/route_test_dump.exs) against tmp/route/manifest.json, through the
# REAL code: the intake normalizer, the fact/side split, the add queue's
# decision, the patch gates (`TargetedEdit.apply_planned/3`) and the block
# lane's target. Writes tmp/route/grade.md.

dir =
  case System.argv() do
    [n] when n in ["3", "4", "5", "combo"] -> "tmp/route-#{n}"
    _ -> "tmp/route"
  end

manifest = Path.join(dir, "manifest.json") |> File.read!() |> Jason.decode!() |> Map.new(&{&1["id"], &1})

answers =
  Path.wildcard(Path.join(dir, "answers-*.json"))
  |> Enum.flat_map(&(&1 |> File.read!() |> Jason.decode!()))
  |> Map.new(&{&1["id"], &1["input"]})

pages = manifest |> Map.values() |> Enum.map(& &1["event"]) |> Enum.uniq() |> Map.new(&{&1, File.read!("#{dir}/page-#{&1}.json")})

grade = fn id ->
  m = manifest[id]
  input = answers[id]
  # A case with no expectation at all is READ THE ROW: a decline or a desk
  # handoff is an answer too, never a failure.
  read_row? = Enum.all?(Map.keys(m), &(&1 in ~w(id event ask pin block_nid)))

  cond do
    is_nil(input) ->
      %{id: id, ask: m["ask"], got: "no answer", ok: false, why: ["missing"]}

    m["decline"] == true and input["decision"] != "decline" ->
      %{id: id, ask: m["ask"], got: "proceeded (#{input["edit_scope"]})", ok: false, why: ["should have declined"]}

    true ->
      case Autogenesis.Intake.__normalize__(input, :evolve) do
        {:decline, reason} ->
          ok = m["decline"] == true or read_row?
          %{id: id, ask: m["ask"], got: "DECLINED: #{reason}", ok: ok, why: if(ok, do: [], else: ["declined"])}

        {:ok, i} ->
          split = Autogenesis.AI.fact_split(i, m["ask"], detect_facts: true)
          fact_values = Process.get(:gen_fact_change) || %{}
          facts = Map.keys(fact_values)
          side = Process.get(:gen_side_asks) || %{}
          Process.delete(:gen_fact_change)
          Process.delete(:gen_side_asks)

          page? = match?({:page, _}, split)
          # A purely adding ask fans out; so do adds beside a small change
          # (targeted / structural, with the change alone in page_request).
          fanned? = page? and i.edit_scope in ["scoped", "targeted", "structural", "look", "words"] and i.additions != []
          json = pages[m["event"]]

          patch =
            cond do
              i.edit_scope != "targeted" -> nil
              i.edits == [] -> "none (lane's own call)"
              match?({:ok, _}, Autogenesis.TargetedEdit.apply_planned(json, i.edits, m["pin"])) -> "applies"
              true -> "REFUSED by the gates"
            end

          block_nid = if i.edit_scope == "block", do: i.block_nid || m["pin"]

          why =
            []
            |> then(fn w ->
              if page? and is_list(m["scope"]) and i.edit_scope not in m["scope"],
                do: w ++ ["scope #{i.edit_scope}, wanted #{Enum.join(m["scope"], "/")}"],
                else: w
            end)
            |> then(fn w ->
              missing = (m["facts"] || []) -- facts
              if missing != [], do: w ++ ["facts missing #{inspect(missing)}"], else: w
            end)
            |> then(fn w ->
              extra = if m["facts"] == nil, do: facts, else: []
              if extra != [], do: w ++ ["facts it should not have read #{inspect(extra)}"], else: w
            end)
            |> then(fn w ->
              wrong = for {k, v} <- m["dates"] || %{}, fact_values[k] != v, do: "#{k} #{inspect(fact_values[k])}, wanted #{v}"
              w ++ wrong
            end)
            |> then(fn w -> if m["artwork"] == true and not Map.has_key?(side, "artwork"), do: w ++ ["no artwork"], else: w end)
            |> then(fn w -> if m["artwork"] != true and Map.has_key?(side, "artwork"), do: w ++ ["artwork it should not have read"], else: w end)
            |> then(fn w -> if m["desk"] == true and not Map.has_key?(side, "elsewhere"), do: w ++ ["not handed to the desk"], else: w end)
            |> then(fn w -> if m["desk"] != true and Map.has_key?(side, "elsewhere"), do: w ++ ["handed to the desk wrongly"], else: w end)
            |> then(fn w -> if m["page"] == false and page?, do: w ++ ["page work where there should be none"], else: w end)
            |> then(fn w -> if m["page"] == true and not page?, do: w ++ ["the page part was dropped"], else: w end)
            |> then(fn w ->
              if is_integer(m["adds"]) and length(i.additions) != m["adds"],
                do: w ++ ["#{length(i.additions)} additions, wanted #{m["adds"]}"],
                else: w
            end)
            |> then(fn w -> if patch == "REFUSED by the gates", do: w ++ ["patch refused"], else: w end)
            # SEVERAL SMALL CHANGES (route combo): exactly the lanes asked, the
            # tree changes as parts (or the one lane), a look riding after.
            |> then(fn w ->
              case m["combo"] do
                [_ | _] = want ->
                  tree = if i.parts != [], do: Enum.map(i.parts, & &1["lane"]), else: if(i.edit_scope in ~w(targeted structural block words), do: [i.edit_scope], else: [])
                  look? = is_binary(i[:look_request]) or i.edit_scope == "look"
                  want_tree = want -- ["look"]

                  cond do
                    Enum.sort(tree) != Enum.sort(want_tree) -> w ++ ["lanes #{inspect(tree)}#{if look?, do: " + look", else: ""}, wanted #{Enum.join(want, " + ")}"]
                    look? != ("look" in want) -> w ++ ["look #{look?}, wanted #{"look" in want}"]
                    true -> w
                  end

                _ ->
                  w
              end
            end)
            # A look beside a small change rides look_request (stress set 5).
            |> then(fn w -> if m["look"] == true and not is_binary(i[:look_request]), do: w ++ ["no look beside the change"], else: w end)
            |> then(fn w ->
              if m["block_nid"] != nil and i.edit_scope == "block" and block_nid != m["block_nid"],
                do: w ++ ["block #{inspect(block_nid)}, wanted #{m["block_nid"]}"],
                else: w
            end)

          got =
            [
              if(page?, do: "page: #{i.edit_scope}#{if fanned?, do: " → add queue ×#{length(i.additions)}", else: ""}", else: "no page work"),
              if(facts != [], do: "facts " <> Enum.map_join(fact_values, ",", fn {k, v} -> "#{k}=#{v}" end)),
              if(side["artwork"], do: "artwork"),
              if(side["elsewhere"], do: "desk: “#{side["elsewhere"]}”"),
              if(patch, do: "patch #{patch}"),
              if(block_nid, do: "block #{block_nid}"),
              if(i[:parts] not in [nil, []], do: "parts " <> Enum.map_join(i.parts, " + ", & &1["lane"])),
              if(is_binary(i[:look_request]), do: "look beside “#{i[:look_request]}”"),
              case {split, m["ask"]} do
                {{:page, pr}, asked} when pr != asked -> "page_request “#{String.slice(pr, 0, 60)}”"
                _ -> nil
              end
            ]
            |> Enum.reject(&is_nil/1)
            |> Enum.join(" · ")

          why = if read_row?, do: [], else: why
          %{id: id, ask: m["ask"], got: got, ok: why == [], why: why}

        other ->
          %{id: id, ask: m["ask"], got: inspect(other), ok: false, why: ["unexpected"]}
      end
  end
end

rows = manifest |> Map.keys() |> Enum.sort() |> Enum.map(grade)
passed = Enum.count(rows, & &1.ok)

table =
  Enum.map_join(rows, "\n", fn r ->
    "| #{r.id} | #{r.ask} | #{r.got} | #{if r.ok, do: "✓", else: "✗ " <> Enum.join(r.why, "; ")} |"
  end)

report = """
# Route test – #{passed}/#{length(rows)} routed as intended

| id | ask | what the real code would do | verdict |
|---|---|---|---|
#{table}
"""

File.write!(Path.join(dir, "grade.md"), report)
IO.puts("#{passed}/#{length(rows)} routed as intended – #{dir}/grade.md")
