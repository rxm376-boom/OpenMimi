defmodule Autogenesis.Templates do
  @moduledoc """
  Read-only registry of pre-built app templates.

  Templates are JSON files in `priv/templates/`, each with this shape:

      {
        "slug": "family-grocery-list",
        "title": "Family Grocery List",
        "icon": "🛒",
        "description": "...",
        "ast": { ... full AST ... }
      }

  Loaded ONCE at module compile-time via @external_resource + a manifest
  cached as a module attribute. This means:

    - Zero per-request file I/O. Template lookups are pure map reads.
    - Touching a template file does NOT hot-reload the module — full
      restart needed to pick up edits. Acceptable trade for a registry
      that should only change at deploy time.

  If you ever need runtime-editable templates (admin tool, user-submitted
  templates), migrate to a DB table without changing this module's public
  API.
  """

  require Logger

  # THE SOURCE directory, not `Application.app_dir/2`.
  #
  # This used to read the _build copy, and mix copies priv/ into _build WITHOUT
  # removing files that were deleted from source. So a template deleted months
  # ago stayed in the compiled corpus forever, and only surfaced the day
  # something forced this module to recompile — as a build failure
  # (`autogenesis-live`, category "utility", from before SKELETON §2 made
  # category an archetype) sitting on top of two phantom templates that were
  # still being compiled in. A deleted template with a VALID archetype would
  # have gone on being routable, which is the failure this prevents.
  #
  # Safe because the corpus is read at COMPILE time and baked into @templates —
  # nothing here is read at runtime, so a release never needs this path.
  @templates_dir Path.expand("../../priv/templates", __DIR__)

  # Register every JSON file as an external resource so the module
  # rebuilds when a template changes during dev.
  @template_files (case File.ls(@templates_dir) do
                     {:ok, files} ->
                       files
                       |> Enum.filter(&String.ends_with?(&1, ".json"))
                       |> Enum.map(&Path.join(@templates_dir, &1))

                     {:error, _} ->
                       []
                   end)

  for file <- @template_files do
    # @external_resource registers each file that EXISTS at compile time, so
    # ADDING one cannot invalidate this module — nothing it knows about changed.
    # The remedy is to edit THIS FILE, and it must be a CONTENT edit: `touch`
    # alone does not work, because the compiler digests the source rather than
    # trusting its mtime (verified Sep 2026 — templates.ex had a newer mtime
    # than the two new templates and mix still did not rebuild). Changing this
    # comment is a legitimate way to do it.
    #
    # Corpus additions: band-practice, meal-train, leaving-do (Sep 6 2026).
    # Corpus additions: the archetype shells (Sep 15 2026, ONE-PASS N4) —
    # shell-gathering, -series, -trip, -day_of, -decision (shell-drive deleted
    # with its shape, UX-AUDIT-9, Sep 20 2026). A CONTENT
    # edit here is what makes mix rebuild this module for NEW files, exactly as
    # the comment above says.
    # Corpus additions: reunion, bar-crawl, bowling-night (Sep 6 2026) — authored
    # on the PLATFORM ROUTE; their findings are in PLATFORM-ROUTE-FINDINGS.md.
    # Corpus addition: workshop (Oct 9 2026, owner) — a class people book and
    # pay for; the manual-lifecycle walk had to bend Event RSVP into one.
    @external_resource file
  end

  # Load and parse all templates at compile time.
  @templates (
               @template_files
               |> Enum.map(fn path ->
                 path
                 |> File.read!()
                 |> Jason.decode!()
               end)
               |> Enum.map(fn t ->
                 # Validate the minimum shape at compile time so a malformed
                 # template fails the build, not a user request.
                 unless is_binary(t["slug"]) and is_binary(t["title"]) and is_map(t["ast"]) do
                   raise "Template missing required fields (slug/title/ast): #{inspect(t)}"
                 end

                 # Optional SUBJECT MODEL tag (multiplayer topology). When
                 # present it must be a real value — a typo here would silently
                 # exempt the template from exemplar preference forever.
                 # Sourced from the canonical Sandbox.Build.valid_subject_models/0.
                 # (An earlier comment feared a compile-time module cycle here —
                 # verified unfounded: Build references nothing back, so this is
                 # a one-way compile dependency, and recompiling the corpus when
                 # the topology enum changes is exactly what we want.)
                 sm = t["subject_model"]

                 unless is_nil(sm) or
                          sm in Autogenesis.Sandbox.Build.valid_subject_models() do
                   raise "Template #{t["slug"]} has invalid subject_model: #{inspect(sm)}"
                 end

                 # SKELETON §2: "category" now carries the ARCHETYPE — the
                 # occasion's shape, which the manager reads. Checked here for
                 # the same reason as subject_model: a typo would silently
                 # exempt the template from every archetype rule forever.
                 cat = t["category"]

                 unless is_nil(cat) or
                          cat in Autogenesis.Sandbox.Build.valid_archetypes() do
                   raise "Template #{t["slug"]} has invalid category/archetype: #{inspect(cat)}"
                 end

                 # An INTRINSIC time shape, carried onto a gallery clone by
                 # Sandbox.carry_template_shape/2.
                 #
                 # `tbd` and `ongoing` need no parameter. `recurring` does, and
                 # the old rule refused it on the grounds that "a template
                 # cannot know a date or a cadence". HALF OF THAT WAS WRONG and
                 # it cost every repeating exemplar its shape: a DATE a template
                 # genuinely cannot know (it would be wrong the following year),
                 # but the Cadence grammar is date-free BY DESIGN — `weekly:thu`,
                 # `monthly:15`, `yearly:10-19` are constants, and
                 # `Cadence.next_occurrence/2` projects them from TODAY with no
                 # anchor. A file on disk knows perfectly well that a book club
                 # is monthly. Refusing to let it say so meant
                 # `settle_declaration("recurring", nil)` downgraded every
                 # series clone to `tbd` — "we have not picked a date yet" on a
                 # page whose whole point is that it repeats.
                 #
                 # So `recurring` is carryable WITH a valid cadence and only
                 # with one. Checked here, at compile time, for the same reason
                 # as the two above: a typo would land silently and forever.
                 lc = t["lifecycle"]
                 lp = t["lifecycle_param"]

                 cond do
                   is_nil(lc) or lc in ~w(tbd ongoing) ->
                     :ok

                   lc == "recurring" and is_binary(lp) and Autogenesis.Cadence.valid?(lp) ->
                     :ok

                   lc == "recurring" ->
                     raise "Template #{t["slug"]} declares recurring with an invalid or missing " <>
                             "lifecycle_param: #{inspect(lp)}. It must be a Cadence — daily, " <>
                             "weekly:<dow>, biweekly:<dow>, monthly:<1-28|last> or yearly:<mm-dd>."

                   true ->
                     raise "Template #{t["slug"]} declares a lifecycle that needs a parameter " <>
                             "(or an unknown one): #{inspect(lc)}. Carryable: tbd, ongoing, and " <>
                             "recurring with a cadence."
                 end

                 # A param without the shape it belongs to is a typo that would
                 # sit there doing nothing.
                 if is_binary(lp) and lc != "recurring" do
                   raise "Template #{t["slug"]} carries a lifecycle_param but declares " <>
                           "#{inspect(lc)}. The param belongs to recurring."
                 end

                 # VIRTUAL-PLAN §3.2: WHERE THE ATTENDEES ARE, declared by the
                 # exemplar because SHAPE CANNOT TELL a remote book club from a
                 # real one — `details_row` already gates the place on the
                 # occasion's shape, and a distributed gathering is a gathering
                 # by every test the platform had. Carried onto a gallery clone
                 # by `Sandbox.carry_template_shape/2`.
                 #
                 # Checked here for the same reason as the three above: a typo
                 # would land silently and forever. Unlike them, absent is the
                 # ordinary case — 73 of the corpus say nothing and mean
                 # in_person, which is exactly what nil already means on a build.
                 ch = t["channel"]

                 unless is_nil(ch) or ch in Autogenesis.Sandbox.Build.channels() do
                   raise "Template #{t["slug"]} has invalid channel: #{inspect(ch)}. " <>
                           "One of #{Enum.join(Autogenesis.Sandbox.Build.channels(), ", ")}, or absent."
                 end

                 # VIRTUAL-PLAN §3.3/§5.2 — IS THE CHANNEL QUESTION LIVE HERE.
                 # A different fact from `channel` and the reason both exist: a
                 # book club, a poker night and a listening party are the same
                 # occasion in a room or on a link, so the host should be ASKED;
                 # the 33 co-located ones (the room IS the point) and the
                 # channel-irrelevant tools should not be, because a fourth chip
                 # row on every create is paid by every host on every event.
                 #
                 # Absent means "do not ask", which is right for 72 of the
                 # corpus and is what every template said before this existed.
                 cf = t["channel_flexible"]

                 unless is_nil(cf) or cf == true do
                   raise "Template #{t["slug"]} has invalid channel_flexible: #{inspect(cf)}. " <>
                           "`true`, or absent — there is no `false`, since absent already means it."
                 end

                 # The two facts are an ANSWER and a QUESTION, so holding both
                 # is a contradiction: a template that declares where its
                 # attendees are has already settled what the chips would ask.
                 if cf == true and not is_nil(ch) do
                   raise "Template #{t["slug"]} declares channel #{inspect(ch)} AND channel_flexible. " <>
                           "One or the other: the declaration is the answer, the flag is the question."
                 end

                 t
               end)
             )

  # ====================================================================
  # THE OFFERABLE SET — what a user may pick, and a build may be routed to
  # ====================================================================
  # THREE SETS, narrowing. The two exclusions have different reasons, so they
  # are named separately rather than folded into one filter:
  #
  #   @templates      every file in priv/templates — the whole corpus.
  #   @offerable      minus @hidden_slugs: the templates only the SERVER picks
  #                   (the record exemplar and the shells, below). Correct and
  #                   cloned by their own doors, but nothing anybody picks off
  #                   a shelf.
  #
  # @offerable is the SINGLE source for both the gallery (list_summaries/0) and
  # routing (routable_slugs/0, routing_catalog/0, by_slugs/1, and the keyword
  # scorer). A reject hand-copied into all three is the shape of drift that lets
  # a template be listed but unroutable.
  #
  # A hidden template stays a first-class template everywhere it is named
  # EXPLICITLY: get_by_slug/1 resolves it, materialize_ast/1 clones it, and
  # corpus/0 keeps it under test.
  #
  # NOT AN EVENT, NOT ON DISK (owner, Sep 25 2026). This list used to park the
  # templates that were not occasions – hidden from the gallery and routing but
  # kept: the pre-pivot business tools (pipeline-crm, rent-roll, job-hunt,
  # cleaning-quotes, salon-booking), the solo tools (schoolhouse, safe-plate,
  # toss-up) and the four trackers (recall, momentum-habits,
  # buddy-workout-tracker, dog-care). All twelve were deleted: nothing could
  # reach them, and every model working in the repo read them as current
  # shapes. The files are parked outside the project, in
  # C:\Users\laptop\Archives\hidden-templates-2026-09-25\.
  #
  # THE RULE: a template earns a place in the corpus only as an occasion, and a
  # mechanic or component worth teaching gets REMADE into one rather than
  # dropped. Re-founded in place (same slug, new identity): tutor-schedule →
  # Sign-Up Slots, shift-board → Volunteer Shifts, food-truck → Pop-Up Kitchen,
  # tonight-guide → Watch Party, chore-chart → Power Chore Day, star-bank →
  # Summer Challenge, oops-exchange → The Penalty Jar, family-grocery-list →
  # The Big Shop, project-tracker → Planning Board (Kanban + assignees),
  # personal-blog → Trip Journal, life-tracker → Deck Night (a `series`).
  # When `drive` was removed (UX-AUDIT-9, Sep 20 2026), its real occasions were
  # re-homed and kept: bake-sale, fundraiser, silent-auction, bowling-night and
  # shift-board to `gathering`; leaving-do to `day_of`; meal-train,
  # project-tracker and star-bank to `series` – each an occasion with a number
  # on it, which is what `outcome_kind: "amount"` is for.
  #
  # NONE OF THOSE OWED A NEW BLOCK, which is worth writing down because it
  # looks like they should have. `expects("gathering")` asks for an Rsvp
  # `:always`, and several routable gatherings have never had one: `Shape` only
  # proposes an expectation that HAS a capability card, and there is no "add
  # an RSVP" card (see its `card_for/1`). `agenda` DOES have one, which is
  # the whole reason shift-board is a `gathering` rather than the `day_of` it
  # first moved to – its shifts each carry their own date, so it spans a
  # festival's days, and a run of show is one day.
  #
  # EVERY TEMPLATE HAS A MEMORIES PAGE (owner, Sep 25 2026): the screen named
  # "after" (`Autogenesis.EventPages`). `template_corpus_test` holds the whole
  # corpus to it, the record exemplar and the shells included.

  # UNROUTABLE, NOT HIDDEN: a template that stays in the gallery (a person
  # may still clone it deliberately) but never rides a generation prompt as
  # an exemplar. Empty after the sweep — every offerable template is now
  # best-in-class by construction — but the lever stays, because routing and
  # gallery presence are separate decisions.
  # VIRTUAL-PLAN §M5: a NEW exemplar lands unroutable and is promoted once
  # `validate_templates.exs` is clean on it — which needs `mix run`, so it is
  # the owner's machine that clears it, not the hand-off. The cost of getting
  # this backwards is not a bad gallery card: a routable exemplar is injected
  # into the prompt and imitated near-verbatim on every generation it routes.
  # (`the-ask` waited here to be promoted; it went with `addressed_to`, which
  # the owner retired on Sep 27 2026 – SETTINGS-PLAN §1.)
  #
  # `looking-back` is here PERMANENTLY, which is the one entry that is not
  # waiting to be promoted. It is the RECORD exemplar the create sheet's
  # past-event door clones (PAST-PLAN §2), and routing it would mean intake
  # classifying a request as something that already happened — the generation
  # lane PAST-PLAN §1 deliberately leaves closed, since `lifecycle_note`'s
  # "dated" body is written for an event that is still coming.
  # The shells are appended below, once @shell_slugs exists — a shell is the
  # clearest case for this lever: correct, cloneable, and the last thing that
  # should teach a generation what a page looks like.
  @unroutable_base ~w(looking-back)

  # PAST-PLAN §2: hidden, and named separately from the shells below. Her rule
  # is that a template earns a gallery card only as an OCCASION, and
  # "something that already happened" is not an occasion anybody picks off a
  # shelf — it is a door on the create sheet. Reachable by slug:
  # `get_by_slug/1` resolves it and `materialize_ast/1` clones it.
  @record_hidden ~w(looking-back)

  @doc """
  The RECORD exemplar's slug — what the create sheet's past-event door clones
  (PAST-PLAN §2).

  Named here so the SERVER owns which exemplar a record is: the client asks for
  a past event and never spells a slug, and `create_past_event` is the only
  caller. `record_template/0` returning nil is what a missing file looks like,
  and the handler refuses rather than cloning something else.
  """
  def record_slug, do: "looking-back"

  @doc "The record exemplar itself, or nil if it is not on disk."
  def record_template, do: get_by_slug(record_slug())

  # ONE-PASS N4 — THE ARCHETYPE SHELLS. One per occasion shape: the page a NEW
  # event starts as, before anything is generated. Same standing as
  # `looking-back` (above) and hidden for the same reason — a shell is not an
  # occasion anybody picks off a shelf, it is what the create path clones, so
  # it earns no gallery card and must never ride a prompt as an exemplar
  # (it is deliberately GENERIC, which is the opposite of what an exemplar is
  # for). Reachable by slug: `get_by_slug/1` resolves it and `materialize_ast/1`
  # clones it, which is the whole contract.
  #
  # Generic BUT PRESENT (owner, Sep 15 2026): a shell's lists open with rows to
  # edit rather than an empty state, because a page that looks unfinished is
  # worse UX than a few edits. `SeedStrip` still empties PARTICIPATION on the
  # clone, so the skeleton arrives full and nobody else's name is on it.
  #
  # SIX SHELLS, SIX ARCHETYPES, AND THAT IS NOW A CONTRACT (AFTER-PLAN §3,
  # Sep 17 2026). `log` was the one shape with no shell on disk, and
  # `front_door_shell/2` named it as the reason it can return nil; the shape is
  # retired, so every archetype the platform admits has a shell and
  # `shell_afterlife_test` fails the day one does not. Every shell also carries
  # an AFTERLIFE — a `role: "memories"` section, shown on the day and leading
  # after — because an event with nowhere for what it leaves behind has nothing
  # to become. Since UX-AUDIT M5 (Sep 18 2026) its PHOTOGRAPHS are the
  # platform's drop, drawn inside that section: the shells declare no pointer
  # and build no picker of their own, because a declared gallery switched the
  # drop off and left every new event a one-photo-at-a-time uploader. The
  # section keeps the occasion's words and a file shelf (`shelf`).
  # FIVE SHELLS, FIVE ARCHETYPES. `shell-drive` was the sixth and its file is
  # deleted (UX-AUDIT-9, owner, Sep 20 2026) along with the shape — a shell is
  # what a NEW event of that shape clones, and there are no new drives.
  @shell_slugs %{
    "gathering" => "shell-gathering",
    "series" => "shell-series",
    "trip" => "shell-trip",
    "day_of" => "shell-day_of",
    "decision" => "shell-decision"
  }

  @doc """
  The shell a NEW event of this shape starts as, or nil when none is authored
  yet. The server owns the mapping: the client names an archetype, never a slug.
  """
  def shell_slug(archetype) when is_binary(archetype), do: Map.get(@shell_slugs, archetype)
  def shell_slug(_), do: nil

  @doc "Every archetype that has a shell on disk, and its slug."
  def shell_slugs, do: @shell_slugs

  @doc """
  Is this a template only the SERVER may choose – the record exemplar or a
  shell? Their own doors (`create_past_event`, the create path) pick them and
  apply the checks that come with them, the past-day check above all. Named
  by a client through the ordinary clone door, a record would come out as a
  forthcoming event wearing the record page (PRODUCT-FLOW "Edit-mode safety
  rails that aren't there"), so that door refuses them.
  """
  def server_owned_slug?(slug) when is_binary(slug),
    do: slug == record_slug() or slug in Map.values(@shell_slugs)

  def server_owned_slug?(_), do: false

  @doc "The shell template itself, or nil if it is not on disk."
  def shell_for(archetype), do: archetype |> shell_slug() |> then(&(&1 && get_by_slug(&1)))

  @shell_hidden Map.values(@shell_slugs)

  @hidden_slugs @record_hidden ++ @shell_hidden

  @offerable Enum.reject(@templates, &(&1["slug"] in @hidden_slugs))

  # The ROUTING set: offerable minus the unroutable — what the intake enum,
  # the routing catalog, by_slugs, and the keyword scorer all draw from. The
  # gallery stays on @offerable; routing and listing deliberately diverge
  # here for the first time (the comment above is the why).
  @unroutable_slugs @unroutable_base ++ @shell_hidden
  @routable Enum.reject(@offerable, &(&1["slug"] in @unroutable_slugs))
  @routable_slugs Enum.map(@routable, & &1["slug"])

  # One line per offerable template: `slug — Title: first sentence`.
  #
  # Deliberately NOT the full descriptions (~350 chars each, ~3k tokens for the
  # set) and deliberately NOT the tags. Tags exist to hand the keyword scorer
  # domain synonyms it cannot infer ("Game Day" says nothing about football);
  # a model reading this catalog infers meaning directly and needs none of
  # that. Title + opening sentence is what routing actually keys on, at about
  # a third of the tokens.
  @routing_catalog Enum.map_join(@routable, "\n", fn t ->
                     opening =
                       (t["description"] || "")
                       |> String.split(~r/(?<=[.!?])\s/, parts: 2)
                       |> List.first()
                       |> to_string()

                     summary =
                       if String.length(opening) > 110 do
                         trimmed =
                           opening
                           |> String.slice(0, 110)
                           |> String.replace(~r/\s+\S*$/, "")

                         trimmed <> "…"
                       else
                         opening
                       end

                     # The subject-model tag rides the catalog line so intake's
                     # exemplar picks can favor structurally-compatible apps —
                     # and it doubles as a worked classification example for the
                     # SUBJECT MODEL policy in intake's own prompt.
                     sm_tag =
                       case t["subject_model"] do
                         s when is_binary(s) -> " [#{s}]"
                         _ -> ""
                       end

                     # SKELETON §2: the archetype rides the line too, so intake
                     # can favour an exemplar of the same occasion shape — a
                     # series routing to a series. Same lane as the subject
                     # model, for the same reason.
                     arch_tag =
                       case t["category"] do
                         a when is_binary(a) -> " {#{a}}"
                         _ -> ""
                       end

                     "#{t["slug"]} — #{t["title"]}#{sm_tag}#{arch_tag}: #{summary}"
                   end)

  @doc """
  Every slug an app build may be routed to.

  Used as the closed `enum` on the intake router's `exemplar_slugs` field, so
  the model physically cannot name a template that does not exist — or one
  that exists but is hidden.
  """
  def routable_slugs, do: @routable_slugs

  @doc """
  Compact catalog of the routable templates for the intake router's prompt.
  See @routing_catalog for why it is titles + opening sentences, not
  descriptions or tags.
  """
  def routing_catalog, do: @routing_catalog

  @doc """
  Resolve slugs to full templates, preserving the caller's order.

  Anything outside @offerable is dropped silently — unknown, retired or
  hidden. The intake router's picks come back through here, so a bad slug
  degrades to a shorter list (and from there to the keyword fallback) instead
  of failing a build. This is the second gate on the same set the router's
  closed enum is built from, deliberately: the enum constrains the model, this
  constrains everything downstream of it.
  """
  def by_slugs(slugs) when is_list(slugs) do
    slugs
    |> Enum.filter(&(is_binary(&1) and &1 in @routable_slugs))
    |> Enum.uniq()
    |> Enum.map(&get_by_slug/1)
    |> Enum.reject(&is_nil/1)
  end

  def by_slugs(_), do: []

  @doc """
  The OFFERABLE templates in registration order (currently file-system order).
  Returns metadata only — no AST — for the gallery list.

  @hidden_slugs are EXCLUDED; see @offerable for why. This is the same set routing uses, so the gallery cannot advertise
  a template the router refuses to reach.

  NOT the corpus — tests that assert over "every shipped template" want
  corpus/0, or hiding a template silently drops it from validation.
  """
  def list_summaries do
    @offerable
    |> Enum.map(fn t ->
      %{
        "slug" => t["slug"],
        "title" => t["title"],
        "icon" => t["icon"] || "✨",
        "description" => t["description"] || "",
        "photo" => Autogenesis.TemplatePhotos.thumbnail(t["slug"]),
        # The occasion's other words, for the gallery's search (WALK-LOG
        # Journeys 30–32: "when are we free", "cabin weekend" and "tickets"
        # found nothing, the words being only in the tags).
        "tags" => List.wrap(t["tags"]),
        # "business" templates get their own gallery section ("For your
        # business"); everything else is the general gallery.
        "category" => t["category"] || "general",
        # VIRTUAL-PLAN §3.2/§5.2. The create sheet PRESELECTS the channel a
        # template declares, which is the "a declared value beats the
        # inference" rule the same lane already applies to the time shape.
        # nil rides as nil: an occasion that has not declared one is one the
        # host answers for themselves.
        "channel" => t["channel"],
        # And whether to ASK. The create sheet shows the three chips on a
        # clone only when the occasion is one the answer changes; everywhere
        # else the template's own nature has answered already.
        "channel_flexible" => t["channel_flexible"] == true,
        # THE OCCASION'S TIME SHAPE, resolved from the archetype the category
        # already declares. The clone's details step states it and asks only
        # for its parameter — a file knows what kind of thing it is, never
        # which day. Resolved HERE so the table lives in one place: a client
        # copy of it is a second contract nothing checks.
        "time_shape" => Autogenesis.Archetype.lifecycle(t["category"])
      }
    end)
  end

  # ── gallery artwork ─────────────────────────────────────────────────────────

  # The card the GALLERY draws for each template: a 16:9 band of the
  # template's own artwork, composed once and painted with the template's own
  # vibe rather than the viewer's theme.
  #
  # Painted here rather than on the client, which is the opposite of what a
  # LIVE event does, and the difference is the point: a live page paints its
  # motif from DesignTokens because the artwork belongs to that page's theme,
  # while a gallery card belongs to the OCCASION it is advertising and must
  # look the same to everybody. The client only has one theme - its own - so a
  # card painted there would be 67 templates in one costume.
  @gallery_card_w 320
  @gallery_card_h 180
  @gallery_art_key {__MODULE__, :gallery_art}

  @doc """
  Painted gallery artwork for every offerable template that has some.

  `%{slug => %{"card" => svg, "accent" => hex, "ink" => hex, "surface" => hex}}`.
  Templates with no motif are simply absent - the gallery falls back to the
  emoji tile it has always drawn, so this is additive on every path.

  Memoized in `:persistent_term`: the corpus is compile-time constant, so the
  composition is the same bytes on every call and there is no invalidation
  question to get wrong.
  """
  def gallery_art do
    case :persistent_term.get(@gallery_art_key, nil) do
      nil ->
        art = build_gallery_art()
        :persistent_term.put(@gallery_art_key, art)
        art

      art ->
        art
    end
  rescue
    _ -> build_gallery_art()
  end

  defp build_gallery_art do
    @offerable
    |> Enum.reduce(%{}, fn t, acc ->
      case gallery_card(t) do
        nil -> acc
        entry -> Map.put(acc, t["slug"], Map.put(entry, "photo", Autogenesis.TemplatePhotos.thumbnail(t["slug"])))
      end
    end)
  end

  defp gallery_card(t) do
    with %{} = raw <- t["motif"],
         {:ok, spec} <- Autogenesis.Motif.parse(raw) do
      theme = template_theme(t)
      subs = Autogenesis.Motif.substitutions(spec, theme)
      roles = Autogenesis.Motif.Palette.resolve(theme)

      # `card` rather than the template's own declared variant: a gallery card
      # is 16:9 at thumbnail size, where the quiet ground clamp reads as a
      # blank rectangle. The variant is a choice about somebody's EVENT page,
      # not about how the exemplar advertises itself.
      case Autogenesis.Motif.svg_for(spec, :card, @gallery_card_w, @gallery_card_h, "subject") do
        nil ->
          nil

        svg ->
          %{
            "card" => Autogenesis.Motif.paint(svg, subs),
            "accent" => roles["accent"],
            "ink" => roles["ink"],
            "surface" => roles["surface"]
          }
      end
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # A template declares its vibe by NAME in its AST; expanding it here is what
  # makes the card wear the occasion's own colours.
  defp template_theme(t) do
    case get_in(t, ["ast", "vibe"]) do
      vibe when is_binary(vibe) -> Autogenesis.Vibes.expand(vibe) || %{}
      %{} = inline -> inline
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  # A copy keeps the template's original voice lines, even after the host
  # renames the event. Index the declared tasks by their source line so an
  # existing copy can show the task without guessing from its rendered title.
  @rundown_reminders (for t <- @templates, {id, title} <- t["rundown_reminders"] || %{},
                          into: %{}, do: {{id, Map.fetch!(t["mimi_voice"], id)}, title})

  def rundown_reminder(id, source_text), do: Map.get(@rundown_reminders, {id, source_text})

  @doc """
  Fetch one template by slug. Returns the full template (with `ast`) or nil.
  """
  def get_by_slug(slug) when is_binary(slug) do
    Enum.find(@templates, fn t -> t["slug"] == slug end)
  end

  def get_by_slug(_), do: nil

  @doc """
  Every app template, full ASTs included — INCLUDING hidden ones.

  This is the set the corpus tests ("every shipped template passes X") must
  iterate. They used to iterate list_summaries/0, which was the same set only
  because nothing was hidden yet; the moment a template is parked, iterating
  the gallery silently stops validating it — and a parked template is exactly
  the one nobody is looking at, so a rot would sit there until it was
  un-parked.
  """
  def corpus, do: @templates

  @doc """
  Compile-time count. Useful for telemetry/health endpoints.
  """
  def count, do: length(@templates)

  # ── EVENT-IMAGE-PLAN: the artwork an exemplar carries ────────────────────
  #
  # A template's motif is what a GALLERY CLONE gets (that lane never runs
  # intake, so it never generates one) and what a routed event falls back to
  # when generation gives up. Both readers are lookups over the corpus baked in
  # at compile time — no file is read at runtime.

  @doc """
  The motif a template declares, parsed and marked as an exemplar's artwork
  rather than the event's own. nil when the template has none, or when its
  fragments would not survive the validator.
  """
  def motif_for(slug) when is_binary(slug) do
    with %{} = template <- get_by_slug(slug),
         %{} = raw <- template["motif"],
         {:ok, spec} <- Autogenesis.Motif.parse(raw) do
      Autogenesis.Motif.from_template(spec)
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def motif_for(_), do: nil

  @doc "Initial artwork shared by the gallery preview, gallery clone and agent draft."
  def artwork_attrs(template) do
    drawing =
      case Autogenesis.Motif.parse(template["motif"]) do
        {:ok, spec} ->
          %{motif: Autogenesis.Motif.from_template(spec), motif_variant: template["motif_variant"]}
        _ -> %{}
      end

    Map.merge(drawing, Autogenesis.TemplatePhotos.attrs(template["slug"]))
  end

  @doc """
  Every offerable template motif for one occasion shape, as `{slug, spec}`.

  The archetype IS the template's category, so "a gathering's artwork" is a
  real answer rather than a guess — which is what makes this defensible as a
  fallback. The motif is decoration keyed to the shape of the occasion, and two
  gatherings sharing a formal language is a much smaller cost than an event
  with no artwork at all.
  """
  def motifs_for_archetype(archetype) when is_binary(archetype) do
    @offerable
    |> Enum.filter(&(&1["category"] == archetype and is_map(&1["motif"])))
    |> Enum.map(fn t -> {t["slug"], motif_for(t["slug"])} end)
    |> Enum.reject(fn {_slug, spec} -> is_nil(spec) end)
  end

  def motifs_for_archetype(_), do: []

  # ====================================================================
  # EXEMPLAR RETRIEVAL — the FALLBACK lane
  # ====================================================================
  # Routing is the intake router's job (Intake.exemplar_slugs): it reads the
  # request in whatever language it was written in and picks by meaning. This
  # keyword scorer is what runs when intake is disabled, errored, or named
  # nothing valid. Deterministic overlap, no LLM call. Title/slug/tag hits
  # weigh 3x description/category hits. Below n hits, top up with RANDOM
  # templates — an unrelated exemplar still teaches the AST doctrine.
  #
  # KNOWN BLIND SPOT, and the reason intake now routes: tokenization splits on
  # [^a-z0-9]+, which treats every non-ASCII character as a delimiter. A
  # request in a non-Latin script tokenizes to NOTHING, and one in a
  # Latin-script language other than English tokenizes to words that cannot
  # intersect an English catalog. Either way every template scores 0 and the
  # random top-up ships two unrelated exemplars. Call nearest_with_source/2,
  # not nearest/2, anywhere that outcome should be visible.

  @stopwords ~w(the and for with that this from your when what have want
                need make made app apps like just can will its our out get
                you all are было new use)

  @doc """
  The n templates most lexically similar to `prompt` (random fill when
  fewer than n match). Returns full templates including "ast".
  """
  def nearest(prompt, n \\ 1) when is_binary(prompt) and is_integer(n) and n > 0 do
    {templates, _source} = nearest_with_source(prompt, n)
    templates
  end

  @doc """
  Like nearest/2, but reports HOW the picks were made:

    * `:keyword` — every pick scored a real lexical hit
    * `:mixed`   — some hits, topped up at random
    * `:random`  — nothing scored; ALL picks are random

  `:random` is the one that matters. It is not an edge case: it is the
  guaranteed outcome for every request not written in English (see the blind
  spot noted above). Because the random top-up returns a well-formed list, a
  build exemplared by coin flip was indistinguishable from a well-routed one
  until this function existed — the slugs looked equally plausible in the
  `generation_costs.exemplars` column either way.
  """
  def nearest_with_source(prompt, n \\ 1) when is_binary(prompt) and is_integer(n) and n > 0 do
    tokens =
      prompt
      |> String.downcase()
      |> String.split(~r/[^a-z0-9]+/, trim: true)
      |> Enum.reject(&(String.length(&1) < 3 or &1 in @stopwords))
      |> MapSet.new()

    hits =
      @routable
      |> Enum.map(fn t -> {template_score(t, tokens), t} end)
      |> Enum.sort_by(fn {score, _} -> -score end)
      |> Enum.filter(fn {score, _} -> score > 0 end)
      |> Enum.take(n)
      |> Enum.map(&elem(&1, 1))

    cond do
      length(hits) >= n -> {hits, :keyword}
      hits == [] -> {random_fill(hits, n), :random}
      true -> {hits ++ random_fill(hits, n), :mixed}
    end
  end

  defp random_fill(hits, n) do
    hit_slugs = MapSet.new(hits, & &1["slug"])

    @routable
    |> Enum.reject(&MapSet.member?(hit_slugs, &1["slug"]))
    |> Enum.take_random(n - length(hits))
  end

  defp template_score(t, tokens) do
    # Tags carry the domain SYNONYMS a title can't ("Game Day" says nothing
    # about football/scores/standings — its tags do). Weighted like titles:
    # they're hand-written truth about what the template is.
    #
    # TAGS ARE WORD-SPLIT, NOT KEPT WHOLE. `tokens` is the prompt split on
    # non-alphanumerics into single words, so a MULTI-WORD tag held as one
    # string could never intersect it — "secret santa", "garage sale",
    # "spaced repetition", "food truck" and 63 others across 30 templates were
    # dead weight, matching nothing, ever. They are also the HIGHEST-signal
    # tags we have (a prompt saying "secret santa" is unmistakably
    # gift-exchange), and they are exactly the case the comment above says
    # tags exist for. Splitting makes each word a 3x-weighted title word.
    # Stopwords are dropped with the same list the prompt side uses, so a tag
    # like "guest list" contributes "guest" without letting "list" become a
    # 3x hit on every prompt containing the word.
    tag_words =
      case t["tags"] do
        l when is_list(l) ->
          l
          |> Enum.filter(&is_binary/1)
          |> Enum.flat_map(fn tag ->
            tag = String.downcase(tag)
            # Keep the whole form too: harmless (a single-word tag is its own
            # split) and preserves any exact-string behaviour.
            [tag | String.split(tag, ~r/[^a-z0-9]+/, trim: true)]
          end)
          |> Enum.reject(&(String.length(&1) < 3 or &1 in @stopwords))
          |> MapSet.new()

        _ ->
          MapSet.new()
      end

    title_words = word_set("#{t["slug"]} #{t["title"]}") |> MapSet.union(tag_words)
    body_words = word_set("#{t["description"]} #{t["category"]}")

    3 * MapSet.size(MapSet.intersection(tokens, title_words)) +
      MapSet.size(MapSet.intersection(tokens, body_words))
  end

  defp word_set(s) do
    s
    |> String.downcase()
    |> String.split(~r/[^a-z0-9]+/, trim: true)
    |> Enum.reject(&(String.length(&1) < 3))
    |> MapSet.new()
  end

  @doc """
  Prepare a template AST to become a REAL build or surface. Generated apps get
  this from finalize_ast's own pipeline; template clones used to skip ALL of
  it, which is why nothing on a cloned template was tap-to-editable and its
  blocks had no node identity:

    * vibe → concrete theme (what every clone site already did),
    * hoist literal text into owner-editable `_cN` content seeds
      (tap-to-edit parity with generated apps),
    * stamp persistent node ids (block ops / quick edit / capture need them).

  The template FILES stay literal + nid-free on purpose — they double as the
  LLM's exemplars, and the model must imitate plain literals (hoisting is the
  platform's job, never the model's). Every clone/seed path calls this.
  """
  def materialize_ast(template_ast) when is_map(template_ast) do
    template_ast
    # Macros first, matching finalize_ast's order (expand -> repair -> stamp).
    # Without this a template could not use the "collections" macro at all — it
    # would clone as an app with a stray "collections" key and no screens. That
    # is why zero of the gallery templates use it, which in turn means the
    # exemplar channel (the one the generator actually imitates) has never been
    # able to demonstrate the standard CRUD path.
    |> Autogenesis.AstMacros.expand()
    |> Autogenesis.Vibes.expand_ast()
    # ...and then REPAIR, which is the rest of the order the comment above
    # claims to be matching. Without it a template can only use shorthand some
    # OTHER pass expands: the `collections` macro works (AstMacros, above), but
    # every repair-backed shorthand — a self-wiring CollectionForm, a swipe
    # twin, `manage: true` — would insert half-built. So no template can
    # demonstrate any of them, which is the exact trap the comment above
    # describes for macros and silently caps what the exemplar channel is
    # allowed to teach.
    #
    # Safe by construction: repair_all/1 is idempotent, every step is
    # safe/3-wrapped, and these are the same passes every generated build goes
    # through — a template can only be moved TOWARD the shape the platform
    # already considers correct.
    |> Autogenesis.AstRepair.repair_all()
    |> Autogenesis.AI.hoist_content()
    |> Autogenesis.NodeIdentity.stamp()
  end

  def materialize_ast(other), do: other

  @doc """
  THE TEMPLATE'S SAMPLE FACTS STAY IN THE GALLERY (walk, Journeys 11 and 12).
  "Meet: The bandstand, Victoria Park" and "Ask for Dami in the yellow
  hi-vis" were shown to guests beside the host's real Rockaway address, and
  Brasa's page said "The Foundry". A template names the state keys that hold
  its made-up places and people in `"samples"` (beside the AST, so the model
  never reads it); the preview keeps them, and a real event starts with them
  empty – the host's editor asks for them with its own placeholder.
  """
  def clear_samples(%{"state" => %{} = state} = ast, keys) when is_list(keys) do
    Map.put(ast, "state", Enum.reduce(keys, state, fn k, acc -> if Map.has_key?(acc, k), do: Map.put(acc, k, ""), else: acc end))
  end

  def clear_samples(ast, _), do: ast
end
