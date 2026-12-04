# Usage: MIX_ENV=test mix run scripts/validate_templates.exs [slug ...]
# Runs the FULL ValidatorSuite (flat) over each template, both raw and materialized.
slugs = System.argv()
dir = Path.join(:code.priv_dir(:autogenesis), "templates")
files = Path.wildcard(Path.join(dir, "*.json"))
files = if slugs == [], do: files, else: Enum.filter(files, &(Path.basename(&1, ".json") in slugs))
Enum.each(files, fn path ->
  doc = path |> File.read!() |> Jason.decode!()
  ast = doc["ast"]
  raw = Autogenesis.ValidatorSuite.flat(ast)
  mat = try do
    Autogenesis.ValidatorSuite.flat(Autogenesis.Templates.materialize_ast(ast))
  rescue e -> ["MATERIALIZE CRASH: " <> Exception.message(e)]
  end
  name = Path.basename(path, ".json")

  # SKELETON §2: the exemplar must satisfy its OWN archetype. This is the
  # forcing function for the pointers — a template that calls itself a
  # day_of and declares no agenda or no claims would teach that shape to
  # every generation routed to it. Advisory everywhere else; hard here.
  # Only ROUTABLE templates: the forcing function exists because exemplars
  # teach generations, and a hidden template never rides a prompt. Hidden
  # operational trackers keep a category for grouping without having to
  # satisfy an occasion's expectations.
  routable? = Enum.member?(Autogenesis.Templates.routable_slugs(), name)

  shape =
    case doc["category"] do
      c when is_binary(c) ->
        build = %{
          id: 0,
          title: doc["title"] || name,
          prompt: doc["description"] || "",
          raw_code: Jason.encode!(ast),
          cost_per_person: nil,
          # GALLERY-SHAPE: a template may DECLARE a time shape (tbd|ongoing),
          # and this stood at nil — so the one archetype expectation that is
          # lifecycle-keyed, {"DatePoll", {:when, :tbd}}, could never fire on
          # the corpus. The gate that exists to catch a tbd exemplar with no
          # way to settle a date was blind to it by construction.
          lifecycle: doc["lifecycle"],
          lifecycle_param: nil,
          # VIRTUAL-PLAN §3.2: same reasoning as the lifecycle line above. A
          # template may DECLARE a channel, and a fake build that omits it is
          # a gate blind to the fact by construction — the shape rules a
          # distributed gathering should be judged by are not the ones a
          # co-located one gets.
          channel: doc["channel"],
          archetype: c
        }

        facts = %{counts: %{going: 0}, open_questions: [], archetype: c, lifecycle: doc["lifecycle"]}

        if routable? do
          Autogenesis.Shape.watch(facts, build, Date.utc_today())
          |> Enum.filter(&String.starts_with?(&1.id, "shape:add:"))
          |> Enum.map(&"archetype(#{c}): #{&1.detail}")
        else
          []
        end

      _ ->
        []
    end

  # EVENT-IMAGE-PLAN — a template may carry its own MOTIF, which is what a
  # gallery clone gets instead of waiting on a model call it never makes. It
  # goes through the same parser and the same whitelist validator as a
  # generated one, so a hand-authored fragment cannot smuggle in anything a
  # generated one could not.
  motif =
    case doc["motif"] do
      nil ->
        []

      raw_motif when is_map(raw_motif) ->
        case Autogenesis.Motif.parse(raw_motif) do
          {:ok, spec} ->
            dropped = length(Map.get(raw_motif, "layers", [])) - length(spec["layers"])

            if dropped > 0,
              do: ["motif: #{dropped} layer(s) rejected by the validator"],
              else: []

          {:error, reason} ->
            ["motif: #{reason}"]
        end

      _ ->
        ["motif: not a map"]
    end

  motif =
    motif ++
      case doc["motif_variant"] do
        nil -> []
        v when is_binary(v) ->
          if v in Autogenesis.Motif.variants(), do: [], else: ["motif_variant: #{v}"]
        _ -> ["motif_variant: not a string"]
      end

  # The template sweep's guard (walk, Journeys 11–16): doubled words, a title
  # said twice, a limit claimed with no limit, a pulse naming nothing.
  lint = doc |> Autogenesis.TemplateLint.check() |> Enum.map(&"lint: #{&1}")

  errs =
    (raw |> Enum.map(&"raw: #{inspect(&1)}")) ++
      (mat |> Enum.map(&"mat: #{inspect(&1)}")) ++ shape ++ motif ++ lint
  if errs == [] do
    IO.puts("OK   #{name}")
  else
    IO.puts("FAIL #{name}")
    Enum.each(Enum.uniq(errs), &IO.puts("     " <> String.slice(&1, 0, 400)))
  end
end)
