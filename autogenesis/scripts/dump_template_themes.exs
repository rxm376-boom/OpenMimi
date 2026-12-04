# Writes the frontend device tests' theme fixture (RENDER-PLAN part 4).
#
#     mix run scripts/dump_template_themes.exs
#
# Templates carry `"vibe"`, and the SERVER expands it into a theme
# (`Vibes.expand_ast/1`, run by AstRepair). A widget test never talks to the
# server, so until this existed every template was drawn in default tokens —
# none in its own density, radius, style or dark mode. This runs the real
# expansion over every template and writes the result the tests read, so the
# fixture is whatever the server would send, not a hand copy of the presets.
#
# Re-run it after changing a preset or a template's vibe.

alias Autogenesis.Vibes

dir = Path.join(File.cwd!(), "priv/templates")
out = Path.expand("../autogenesis_frontend/test/support/template_themes.json", File.cwd!())

themes =
  dir
  |> File.ls!()
  |> Enum.filter(&String.ends_with?(&1, ".json"))
  |> Enum.sort()
  |> Enum.flat_map(fn file ->
    slug = Path.rootname(file)
    decoded = dir |> Path.join(file) |> File.read!() |> Jason.decode!()

    case decoded["ast"] do
      ast when is_map(ast) -> [{slug, Vibes.expand_ast(ast)["theme"]}]
      _ -> []
    end
  end)
  |> Map.new()

vibes = Map.new(Vibes.ids(), &{&1, Vibes.expand(&1)})

File.write!(out, Jason.encode!(%{"templates" => themes, "vibes" => vibes}, pretty: true) <> "\n")
IO.puts("wrote #{map_size(themes)} template themes and #{map_size(vibes)} vibes to #{out}")
