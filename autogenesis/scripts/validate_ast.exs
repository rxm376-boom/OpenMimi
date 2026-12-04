# Usage: $env:MIX_ENV="test"; mix run scripts/validate_ast.exs <path.json> [path.json ...]
#
# Runs the FULL ValidatorSuite (flat) over an ARBITRARY build AST, raw and
# materialized — the platform-route equivalent of validate_templates.exs, which
# can only see priv/templates and keys everything off a filename.
#
# WHY THIS EXISTS. A platform-route test hands the builder a bare user sentence
# plus the create-sheet chips and gets back a BUILD, not a template: no slug, no
# category, no envelope. There was no way to run the real validators over one,
# so the only judgement available was reading it — and reading is exactly what
# misses the defects a validator names in one line.
#
# Accepts either a bare AST object or a wrapper carrying it under "ast".
#
# IT REPAIRS FIRST, because that is what the ROUTE does. `AstRepair.repair_all/1`
# runs at ai.ex:13849 and `ValidatorSuite.run/1` at 13880, so a real build is
# never judged raw — `navigate_to` becomes a real navigate action, an authorization
# guard is hoisted, a managed list gains its data_source. validate_templates.exs
# is right to run RAW (a corpus template gets no repair pass), and copying that
# here made this script stricter than production: it failed a legal build for an
# "unreachable" screen the repair reaches. Errors the repair CLEARS are still
# printed, marked `~`, because "what did the doctrine let through that repair had
# to fix" is exactly the signal a platform-route test is looking for. Only the
# post-repair set decides the exit code.
#
# EXITS NON-ZERO ON ANY ERROR, deliberately. Three agents independently
# reported that the existing lint gate "exits 0 in every case, including the
# broken ones", so "must validate clean" could not be asserted by a script,
# only by reading the output. A gate that cannot fail is not a gate.
# EXPAND GLOBS OURSELVES. PowerShell does not expand `*.json` before handing
# argv to mix, so `scripts/validate_ast.exs tmp/platform-route/*.json` arrived
# as one literal path and File.read! raised. Path.wildcard on every argument
# makes the same command line work in PowerShell, cmd and a Unix shell (where
# the shell has already expanded it and each path just matches itself).
paths =
  System.argv()
  |> Enum.flat_map(fn arg ->
    case Path.wildcard(arg) do
      [] -> [arg]
      matches -> matches
    end
  end)
  |> Enum.uniq()
  |> Enum.sort()

if paths == [] do
  IO.puts("usage: mix run scripts/validate_ast.exs <path.json> [...]")
  System.halt(2)
end

failed =
  Enum.reduce(paths, 0, fn path, acc ->
    doc = path |> File.read!() |> Jason.decode!()
    ast = doc["ast"] || doc
    name = Path.basename(path)

    # ValidatorSuite.flat/1 returns a MapSet, not a list, so the original
    # `raw ++ mat` raised ArgumentError on EVERY input — this gate had never
    # actually run. Enum.to_list/1 handles both a MapSet and the rescue's list.
    flat = fn tree ->
      tree |> Autogenesis.ValidatorSuite.flat() |> Enum.to_list()
    end

    before = flat.(ast)

    repaired =
      try do
        Autogenesis.AstRepair.repair_all(ast)
      rescue
        _ -> ast
      end

    mat =
      try do
        Autogenesis.Templates.materialize_ast(repaired) |> flat.()
      rescue
        e -> ["MATERIALIZE CRASH: " <> Exception.message(e)]
      end

    errors = (flat.(repaired) ++ mat) |> Enum.uniq() |> Enum.sort()
    cleared = (before -- errors) |> Enum.uniq() |> Enum.sort()

    if errors == [] do
      IO.puts("OK    #{name}#{if cleared == [], do: "", else: "  (#{length(cleared)} repaired)"}")
      Enum.each(cleared, &IO.puts("        ~ " <> to_string(&1)))
      acc
    else
      IO.puts("FAIL  #{name}  (#{length(errors)})")
      Enum.each(errors, &IO.puts("        - " <> to_string(&1)))
      Enum.each(cleared, &IO.puts("        ~ " <> to_string(&1)))
      acc + 1
    end
  end)

IO.puts("\n#{length(paths) - failed}/#{length(paths)} clean")
if failed > 0, do: System.halt(1)
