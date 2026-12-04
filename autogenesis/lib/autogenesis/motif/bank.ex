defmodule Autogenesis.Motif.Bank do
  @moduledoc """
  The curated artwork bank: where an event's motif comes from by default.

  ARTWORK-PLAN §1. The generator used to run on every build — one Haiku call,
  a few thousand output tokens of SVG geometry, about two cents an event, and
  the result was artwork nobody at Mimi had ever looked at. This module is the
  other answer: a set of motifs authored once, rendered, *seen*, and retrieved
  in a map read.

  Generation did not go away. It moved to being the UPGRADE — `regenerate_motif`
  and `MotifRunner.enqueue_request/2`, which is a host asking for something of
  their own. That is the one path that still spends a model call, and it is the
  one where somebody cared enough to ask.

  ## What a bank entry is

  The same block a template's `"motif"` key already carries, plus tags:

      {
        "id": "tide-rule",
        "variant": "subject",
        "card": {"panel": "band"},
        "tags": {
          "archetypes": ["day_of", "trip"],
          "keywords": ["beach", "pool", "summer"],
          "language": "organic"
        },
        "layers": [ ... ]
      }

  Loaded at COMPILE time from `priv/motifs/`, the SOURCE directory and not the
  `_build` copy — the same trap `Templates` documents, where mix copies `priv/`
  forward without removing what was deleted and a dead entry stays in the
  compiled corpus for months. Adding a file does not invalidate this module
  (`@external_resource` only registers what existed at compile time); edit the
  content of this file to force the rebuild, exactly as `Templates` says.

  ## Why every entry must carry a figure AND a figure_wide

  Not a style rule — two surfaces' geometry, and both are enforced at compile
  time because an entry that breaks either is our bug rather than a model's.

  `figure` is the PICKER's. The `:card` surface draws `ground` and `figure`, and
  the picker tile IS a card render. A ground-only entry is a texture, and four
  textures side by side are four tiles of noise a host cannot choose between.
  The first contact sheet showed this plainly.

  `figure_wide` is the HERO's, and it was a rule nobody had written down until
  tranche 2 broke it eight times. The band composes at 10:3; with no wide layer
  the hero falls back to the square `figure` and cover-fits it, which magnifies
  it about four times and shows a strip through its middle. Every entry of
  tranche 1 carried one and nothing asked for it — so the guard now does.

  ## What a figure has to survive

  Three windows, none of them the whole box. The card shows y 24..76 of the
  100-box; a quiet hero shows y 5..95; a bold hero shows x 67..233 of the
  300-wide one. And since MOTION-PLAN §11.4 there is a fourth: an entry that
  declares `motion` is drawn ALONE at sprite size, so its figure has to read as
  ONE OBJECT. confetti-fall's is a ring of dashes, and a falling scatter of
  scatters is noise — which is why it declares nothing.

  ## Every entry declares a motion, or says "none" out loud

  `theme.motion` defaults to ON, so an entry that quietly declares nothing is an
  event whose motion switch moves nothing. That was the bank for four tranches:
  41 of 50 motifs sat still while the control said they ran, and the only thing
  the switch did for them was the page ground's breathe — which MOTION-PLAN
  §11.1 had already MEASURED as invisible (2.4% of pixels, by at most 10 of
  255). A control that does nothing is worse than no control.

  The rule the sprite sheet supports: **an OBJECT drifts; a TEXTURE or a
  LANDSCAPE does not.** Forty-two figures read as one thing you could watch
  cross a page. Eight do not and opt out explicitly — `confetti-fall` (a ring of
  dashes: a falling scatter of scatters is noise), `grid-plot`, `lane-dash`,
  `terrazzo-chip`, `topo-ridge`, `tide-rule`, `calm-arc` and `stage-curtain`
  (landscapes and places, not things). `fall` is reserved for what actually
  falls; an object that does not fall reads as DROPPING, while drifting up reads
  as buoyant, which is the register an invite wants.

  Assigned by `priv/dev/motion_pass.py` over the whole corpus at once rather
  than per tranche, because fall-versus-float is only judgeable by seeing all
  fifty together — spread across five authoring scripts it drifted badly.

  ## The corpus is 50 entries (tranches 1-5)

  This line is also the TOUCH. `@external_resource` only registers the files
  that existed when this module last compiled, so adding a motif to `priv/motifs`
  does not invalidate it — the new entry is simply invisible to routing while
  every check reports it fine. Editing this file is what forces the rebuild, and
  the count is the fact that changed, so it is the honest thing to edit.

  ## Two events will wear the same drawing

  Stated here because it is the trade the whole change rests on (ARTWORK-PLAN
  §4). What tells two potlucks apart is the palette — 23 vibe presets, resolved
  at render time against role names, so the stored SVG is byte-identical and
  only the substitution map differs — the frame, and the host's own word over
  the artwork through `Motif.Display`. Those three stop being decoration the
  day this ships and become the thing carrying the difference.
  """

  # THE SOURCE directory, not `Application.app_dir/2`. See the moduledoc, and
  # `Templates`' longer version of the same warning.
  @bank_dir Path.expand("../../../priv/motifs", __DIR__)

  @bank_files (case File.ls(@bank_dir) do
                 {:ok, files} ->
                   files
                   |> Enum.filter(&String.ends_with?(&1, ".json"))
                   |> Enum.sort()
                   |> Enum.map(&Path.join(@bank_dir, &1))

                 {:error, _} ->
                   []
               end)

  for file <- @bank_files do
    # Adding a file cannot invalidate this module — nothing it already knows
    # about changed. Edit this comment to force the rebuild.
    #
    # Tranche 1 (Sep 10 2026): bloom-scatter, confetti-fall, grid-plot,
    # lane-dash, star-drift, terrazzo-chip, tide-rule, topo-ridge.
    #
    # Tranche 4 (Sep 11 2026): aperture-blades, bolt-fix, fish-leap, pad-press,
    # parcel-tie, seed-row, spoke-wheel, wing-arc.
    #
    # Tranche 5 (Sep 11 2026): bottle-pour, candle-glow, chess-file, climb-hold,
    # cone-scoop, court-net, desk-lamp, mic-stand, note-staff, pan-simmer,
    # placard-raise, puzzle-piece, sail-tack, stage-curtain, surf-curl,
    # train-track, vinyl-spin, yarn-loop.
    @external_resource file
  end

  @languages ~w(geometric organic)

  @entries (
              @bank_files
              |> Enum.map(fn path -> {path, path |> File.read!() |> Jason.decode!()} end)
              |> Enum.map(fn {path, raw} ->
                name = Path.basename(path)

                spec =
                  case Autogenesis.Motif.parse(raw) do
                    {:ok, spec} ->
                      spec

                    {:error, why} ->
                      # A model's motif that fails to parse is dropped and the
                      # event renders plain. A BANK entry that fails to parse is
                      # ours, and it fails the build.
                      raise "Bank entry #{name} does not parse: #{why}"
                  end

                # BOTH, and it is one guard for two surfaces. `figure` is the
                # picker's geometry: the tile IS a card render, and the card
                # draws ground + figure, so a ground-only entry is a texture
                # nobody can choose between. `figure_wide` is the HERO's: the
                # band composes at 10:3, and without a wide layer the hero
                # cover-fits the square figure and magnifies it about four
                # times. Every entry of tranche 1 carried one and nothing
                # required it, which is exactly how tranche 2 shipped eight
                # without — caught by rendering, not by review.
                for role <- ["figure", "figure_wide"] do
                  unless Enum.any?(spec["layers"], &(&1["role"] == role)) do
                    raise "Bank entry #{name} has no #{role} layer — see the moduledoc"
                  end
                end

                # MOTION-PLAN §11 — a declared motion that PARSED TO NOTHING is
                # a typo in our own artwork, and `Motif.parse/1` drops it
                # silently because that is the right answer for model output.
                # Here it is a build failure, for the same reason a bank entry
                # that does not parse is: unlike model output, this is ours.
                if is_map(raw["motion"]) and is_nil(spec["motion"]) do
                  raise "Bank entry #{name} declares a motion that parses to nothing: " <>
                          "#{inspect(raw["motion"])} — effect must be one of " <>
                          "#{inspect(Autogenesis.Motif.effect_kinds())}"
                end

                # AND EVERY ENTRY HAS TO HAVE MADE THE CHOICE. `theme.motion`
                # defaults to ON, so an entry that quietly declares nothing is
                # an event whose motion switch moves nothing — which is how 41
                # of 50 motifs sat still while the control said they ran.
                # Silence is no longer an answer: a motion, or the word "none",
                # which `Motif.parse/1` drops to nil exactly like any other
                # non-map and which says an author looked.
                case raw["motion"] do
                  %{} ->
                    :ok

                  "none" ->
                    :ok

                  other ->
                    raise "Bank entry #{name} declares motion #{inspect(other)}. Every entry " <>
                            "must declare one or opt out with \"none\" — see the moduledoc"
                end

                tags = raw["tags"] || %{}
                archetypes = tags["archetypes"] || []
                keywords = tags["keywords"] || []
                language = tags["language"]

                unless is_list(archetypes) and archetypes != [] and
                         Enum.all?(archetypes, &is_binary/1) do
                  raise "Bank entry #{name}: tags.archetypes must be a non-empty list of strings"
                end

                valid = Autogenesis.Sandbox.Build.valid_archetypes()

                for a <- archetypes do
                  unless a in valid do
                    raise "Bank entry #{name}: unknown archetype #{inspect(a)}"
                  end
                end

                unless is_list(keywords) and Enum.all?(keywords, &is_binary/1) do
                  raise "Bank entry #{name}: tags.keywords must be a list of strings"
                end

                unless language in @languages do
                  raise "Bank entry #{name}: tags.language must be one of #{inspect(@languages)}"
                end

                %{
                  "id" => spec["id"],
                  # Marked at load, so nothing downstream has to remember to do
                  # it. `Motif.from_template?/1` still checks for "template"
                  # specifically, so `MotifRunner.skip?/2` is untouched: a bank
                  # motif is artwork the event HAS, which is the whole point of
                  # the flip.
                  "spec" => Map.put(spec, "source", "bank"),
                  "archetypes" => archetypes,
                  "keywords" => Enum.map(keywords, &String.downcase/1),
                  "language" => language
                }
              end)
            )

  @by_id Map.new(@entries, &{&1["id"], &1})

  @doc "Every bank entry, ordered by id."
  def all, do: @entries

  @doc "How many motifs the bank holds."
  def count, do: length(@entries)

  @doc "Every id in the bank, sorted."
  def ids, do: Enum.map(@entries, & &1["id"])

  @doc "One entry's spec by id, or nil."
  def get(id) when is_binary(id) do
    case Map.get(@by_id, id) do
      nil -> nil
      entry -> entry["spec"]
    end
  end

  def get(_), do: nil

  @doc "The languages a bank entry may declare."
  def languages, do: @languages

  @doc """
  Pick artwork for one event: `{chosen_spec, alternate_specs}`.

  `brief` is the same shape `MotifRunner.brief/2` builds — archetype, title,
  prompt — plus a `seed` (the build id) that makes every tie deterministic, so
  a second call for the same event never moves the artwork under a host who is
  already looking at it.

  Returns `{nil, []}` on an empty bank, which every caller treats as "this
  event has no artwork" — exactly what a failed generation used to mean.

  ## The strip is chosen for VARIETY, not for rank

  Taking the top `n` by score gives a strip of near-identical tiles, because
  what scores alike tends to look alike. So the alternates are filled by walking
  the ranked list preferring a `language` the strip has not shown yet. That is
  the generator's own instruction to itself — "three motifs, DIFFERENT FROM
  EACH OTHER, not three shades of one idea" — applied to retrieval.
  """
  def pick(brief, n \\ 12) when is_map(brief) and is_integer(n) and n > 0 do
    case shortlist(brief, n) do
      [] -> {nil, []}
      [chosen | rest] -> {chosen, rest}
    end
  end

  @doc """
  The same ranking as `pick/2`, as a flat list of specs, best first.

  ONE implementation, two callers: the create path takes the head and holds a
  few, and the PICKER draws the whole thing. The picker deliberately does not
  read the stored `motif_options` column for its candidates — the bank is a
  compile-time constant and this is deterministic from the build id, so a strip
  of any length recomposes for free at read time instead of being carried on
  every build row for ever.
  """
  def shortlist(brief, n) when is_map(brief) and is_integer(n) and n > 0 do
    case @entries do
      [] ->
        []

      entries ->
        seed = brief_seed(brief)
        words = words_of(brief)
        archetype = brief[:archetype] || brief["archetype"]

        ranked =
          entries
          |> Enum.map(fn e -> {score(e, archetype, words), tiebreak(e, seed), e} end)
          |> Enum.sort_by(fn {score, tie, _} -> {-score, tie} end)
          |> Enum.map(fn {_, _, e} -> e end)
          |> neutral_first(words)

        # SEED THE WALK WITH THE HEAD'S LANGUAGE. Without it the diversity walk
        # starts blind and the first two tiles in the strip are routinely the
        # same language — which is the one thing the walk exists to prevent.
        # Missed for a while because the walk was tested in isolation on a
        # synthetic list; only running the whole composition showed it.
        [best | rest] = ranked

        [best | varied(rest, n - 1, MapSet.new([best["language"]]))]
        |> Enum.map(& &1["spec"])
    end
  end

  def shortlist(_, _), do: []

  @doc """
  The bank's own diversity walk, exposed so a test can pin it without reaching
  through `pick/2`'s scoring.

  Takes entries in rank order and returns at most `n`, preferring an unshown
  `language` at every step before repeating one.
  """
  def varied(entries, n) when is_list(entries) and is_integer(n) do
    varied(entries, n, MapSet.new())
  end

  @doc """
  The same walk, told which languages the strip has ALREADY shown.

  The head of a shortlist is chosen by score, not by variety, so the walk that
  fills the rest has to start from what the head put on screen.
  """
  def varied(entries, n, seen) when is_list(entries) and is_integer(n) do
    varied(entries, n, seen, [])
  end

  defp varied(_entries, n, _seen, acc) when length(acc) >= n, do: Enum.reverse(acc)
  defp varied([], _n, _seen, acc), do: Enum.reverse(acc)

  defp varied(entries, n, seen, acc) do
    fresh = Enum.find(entries, &(&1["language"] not in seen))

    case fresh || List.first(entries) do
      nil ->
        Enum.reverse(acc)

      taken ->
        seen =
          if fresh, do: MapSet.put(seen, taken["language"]), else: MapSet.new([taken["language"]])

        varied(List.delete(entries, taken), n, seen, [taken | acc])
    end
  end

  # THE ORDER THAT MATTERS: one keyword < the archetype < two keywords, and a
  # word in the TITLE beats the same word in the prompt.
  #
  # Both halves were found by running this, not by reasoning about it. A flat
  # keyword weight made "Road trip to Austin / carpool" tie with the archetype
  # `gathering` — two of the host's own words against the platform's most
  # generic bucket — and the tiebreak then decided it, which is a coin flip
  # standing in for a judgement. And levelling title with prompt made a
  # birthday tie with a night-out motif, because "birthday" in the name and
  # "drinks" in the description counted the same. The title is what intake
  # distilled; the prompt is everything the host typed, noise included.
  @archetype_weight 4
  @title_weight 4
  @prompt_weight 2

  defp score(entry, archetype, {title, prompt}) do
    from_archetype =
      if is_binary(archetype) and archetype in entry["archetypes"],
        do: @archetype_weight,
        else: 0

    from_words =
      Enum.reduce(entry["keywords"], 0, fn keyword, acc ->
        cond do
          keyword_hit?(keyword, title) -> acc + @title_weight
          keyword_hit?(keyword, prompt) -> acc + @prompt_weight
          true -> acc
        end
      end)

    from_archetype + from_words
  end

  # NOTHING THE EVENT SAID MATCHED (owner, Oct 1 2026). Then the archetype
  # alone ranked every drawing alike and the tiebreak chose – a book for a
  # Friendsgiving, a fishing rod for a team lunch: a subject that tells the
  # guest something untrue. With no keyword hit anywhere, a drawing that
  # depicts no particular thing leads; the strip behind it is unchanged, so
  # the host still has every other one a tap away.
  @neutral ~w(confetti-fall star-drift terrazzo-chip)

  defp neutral_first(ranked, words) do
    if Enum.any?(ranked, &(keyword_score(&1, words) > 0)) do
      ranked
    else
      {neutral, rest} = Enum.split_with(ranked, &(&1["id"] in @neutral))
      neutral ++ rest
    end
  end

  defp keyword_score(entry, {title, prompt}) do
    Enum.count(entry["keywords"], &(keyword_hit?(&1, title) or keyword_hit?(&1, prompt)))
  end

  # A multi-word keyword ("road trip") is a hit when every one of its words is
  # present; a single word is a plain membership test. Matching the phrase
  # against the raw string instead would miss "a trip on the road" and also
  # never fire for a request written with different punctuation.
  defp keyword_hit?(keyword, words) do
    case String.split(keyword, ~r/[^a-z0-9]+/, trim: true) do
      [] -> false
      [one] -> MapSet.member?(words, one)
      many -> Enum.all?(many, &MapSet.member?(words, &1))
    end
  end

  # `{title words, prompt words}`, lowercased. SETS, not lists: a keyword is
  # present or it is not, and letting frequency in would rank a rambling prompt
  # above a precise one.
  defp words_of(brief) do
    {word_set(brief[:title] || brief["title"]), word_set(brief[:prompt] || brief["prompt"])}
  end

  defp word_set(text) when is_binary(text) do
    text
    |> String.downcase()
    |> String.split(~r/[^a-z0-9]+/, trim: true)
    |> MapSet.new()
  end

  defp word_set(_), do: MapSet.new()

  # Deterministic per (event, entry), so equal scores order stably for one event
  # and differently across events. Without it every event with no keyword hit
  # would get the same first tile, and the bank would look like one motif.
  defp tiebreak(entry, seed), do: :erlang.phash2({seed, entry["id"]})

  defp brief_seed(brief) do
    brief[:seed] || brief["seed"] || brief[:build_id] || brief["build_id"] || 0
  end
end
