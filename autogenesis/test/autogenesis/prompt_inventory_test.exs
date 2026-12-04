defmodule Autogenesis.PromptInventoryTest do
  @moduledoc """
  WHAT THE MODEL ACTUALLY RECEIVES.

  In June 2026 commit 1d20059 removed 39 of the doctrine's 42 worked component
  examples — including Spinner's, which was the only thing that said
  `is_loading` takes a `"$state.loading"` binding rather than a literal. The
  generated prop index arrived 21 commits later and restored the prop NAMES for
  all 180 components; it has never carried the value shapes. Nobody noticed for
  eight months, because nothing ever looked at the assembled string.

  This is the ratchet. It does not pin the prompt's bytes — that would fail on
  every edit and get deleted. It pins that the CONTRACTS are findable in it and
  that no doctrine section has quietly stopped being sent. A pass that removes
  teaching has to edit a list here on purpose, which is the whole point:
  compression should be a decision, not a side effect.

  It deliberately does NOT count worked examples. Teaching is migrating out of
  doctrine prose and into the tables (`@prop_shapes`, `@action_payloads`) and
  into the exemplars, which is the right direction — a guard that fires when
  somebody does that is a guard they delete.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ComponentReference

  setup_all do
    # TWO artifacts, because the prompt is two system blocks. `catalog` is the
    # cached one; `topics` is the `cache: false` block appended after it, which
    # carries every live topic's schema and why/when brief. A test that reads
    # only the catalog cannot see a topic contract at all — the blind spot that
    # produced six "TOPIC SCHEMAS is referenced and absent" findings.
    %{
      catalog: Autogenesis.AI.__prompt_catalog__(:generate),
      topics: Autogenesis.AI.__prompt_topics__()
    }
  end

  # MATCH THE ARTIFACT, NOT THE SOURCE. `component_line/1` emits
  # "  Spinner: is_loading{...}" with a two-space indent. Asserting on the
  # indented form once matched nothing and failed all 180 components at once —
  # the same source-vs-artifact mistake this whole test file exists to catch,
  # made inside it. The fix then was to match the flattened line, because
  # `compact_doctrine/1` stripped every line's indentation.
  #
  # IT NO LONGER DOES (Sep 6 2026 — indentation and the ==== rulers are part of
  # the prompt again). So these assertions go through `catalog_lines/1`, which
  # trims each line before matching: what is asserted here is CONTENT, and a
  # test that also pins LAYOUT would fail the next time we decide how the
  # document should look. Anchoring stays — matching anywhere in the catalog
  # would let a passing mention hide a missing line.
  defp catalog_lines(c), do: c |> String.split("\n") |> Enum.map(&String.trim_leading/1)

  defp index_line?(lines, name), do: Enum.any?(lines, &String.starts_with?(&1, name <> ": "))

  test "every component the builder may use has a line in the index", %{catalog: c} do
    lines = catalog_lines(c)

    taught =
      ComponentReference.components()
      |> Enum.map(fn {n, _, _, _} -> n end)
      |> Enum.reject(&(&1 in ComponentReference.retired_from_index()))

    missing = Enum.reject(taught, &index_line?(lines, &1))

    assert missing == [],
           "components declared but absent from the rendered index: #{inspect(missing)}"
  end

  # A retired component whose NAME the doctrine still says is allowed only when
  # the mention is deliberate and justified here. Empty is the goal. This exists
  # because some names are ordinary words (Menu, Tabs, Icon, Link) and a future
  # retirement may legitimately need to keep one sentence — but it has to be an
  # argued exception, not an oversight.
  @allowed_mentions %{}

  test "a retired component is genuinely not injected", %{catalog: c} do
    # Retiring means the builder stops hearing about it — the component stays in
    # @components so old builds still render, validate and repair.
    #
    # THE INDEX LINE IS NOT ENOUGH, and checking only that was this test's own
    # bug. Every one of CATALOG-PLAN's retire candidates is ALSO taught by name
    # in doctrine prose (StatCard 26 times, Tabs 8, Sparkline 8), and
    # `PICK THE COMPONENT FIRST` — the anti-hand-build routing table — points at
    # several of them. Dropping the index line while the prose still routes to a
    # component tells the model to use a node whose props it was never given,
    # which is worse than either half alone. So: the NAME must be gone from the
    # assembled catalog, not just the index.
    lines = catalog_lines(c)

    for name <- ComponentReference.retired_from_index() do
      refute index_line?(lines, name), "#{name} is retired from the index but still injected"

      unless Map.has_key?(@allowed_mentions, name) do
        refute Regex.match?(~r/\b#{Regex.escape(name)}\b/, c),
               "#{name} is retired, but the doctrine still teaches it by name. " <>
                 "Remove the prose in the same commit as the retirement (or add it to " <>
                 "@allowed_mentions here with a reason) — an index line removed while " <>
                 "the prose still routes to the component is the worst of both halves."
      end
    end
  end

  test "every action value macro is taught somewhere in the prompt", %{catalog: c} do
    # The nine `resolve_action_value` clauses. A macro the executor honours and
    # the prompt never names is one the model has to guess — which is how
    # "$uuid" gets written instead of "$generate_id".
    for macro <- ~w($generate_id $now $today $context. $member. $profile.owner
                    $action_payload $state. $local.) do
      assert String.contains?(c, macro), "value macro #{macro} is not taught"
    end
  end

  test "the icon vocabulary is injected, not left to be guessed", %{catalog: c} do
    names = ComponentReference.icon_names()
    assert length(names) > 200

    # All of them, not a sample: a random sample makes this test flaky, and a
    # flaky test is one somebody deletes.
    missing = Enum.reject(names, &String.contains?(c, &1))
    assert missing == [], "icons in the table but not in the prompt: #{inspect(missing)}"
  end

  # The 21 ==== sections of the doctrine, by a stable prefix of each title —
  # long enough to be distinctive, short enough that rewording the trailing
  # prose does not fire this. THIS IS THE GUARD, and it replaced a cruder one.
  #
  # The first version counted worked examples ({"type": "…") and put a floor
  # under the number. That was wrong twice over: the count says nothing about
  # quality, and — worse — it PENALISED THE MIGRATION WE WANT. Moving a worked
  # example out of prose and into a table (`@prop_shapes`, `@action_payloads`)
  # is the right refactor, and it lowers the count. A guard that fires at
  # somebody doing the right thing is a guard they delete.
  #
  # Section names don't care where the teaching lives. They only notice when a
  # whole section stops being sent, which is what actually happened in June.
  @doctrine_sections [
    "THE ONE PRINCIPLE: DECLARATIVE TRE",
    "THREE TIERS OF STATE — AND THE BRI",
    "SUBJECT MODEL — WHO OPENS THIS EVENT",
    "CANONICAL FRESH-BUILD AST SHAPE",
    "VIBE — the app's look is ONE token",
    "PICK THE COMPONENT FIRST — the ant",
    "LAYOUT PRIMITIVES — the enterprise",
    "TYPOGRAPHY — use the full ramp, in",
    "STYLING VOCABULARY (you select INT",
    "DATA DISPLAY",
    "FORM INPUTS — drafts bind to $loca",
    "ACTIONS — shapes and high-leverage",
    "DERIVED KEYS — auto-recomputed; ho",
    "TIME, FORMATTING & CONDITIONAL STY",
    # DOCTRINE-AUDIT §2.1 (Sep 6 2026): split OUT of the TIME section above,
    # where 619 of its 683 lines had nothing to do with time or formatting.
    "MORE ACTIONS — the rest of the clo",
    "MORE INPUT & DISPLAY COMPONENTS (c",
    "DURABLE COLLECTIONS — persistent r",
    "SCHEDULED ACTIONS — the app acts o",
    "TRIGGERS — the app reacts to its O",
    "EVENTS PLATFORM CONTRACTS — epochs",
    "FOUR PROVEN PATTERNS — each is ONE",
    "BEFORE YOU OUTPUT — the single fin",
    "AVOID — the mistakes that cause re",
    # SIX SECTIONS THIS LIST USED TO MISS. Every one has its own ==== ruler in
    # ai.ex and none was pinned, so June could have taken any of them and this
    # ratchet would have passed. They were also what made the audit's section
    # measurement wrong: the extractor keyed off THIS list, so an unpinned
    # section was silently attributed to the pinned one above it, which is how
    # "EVENTS PLATFORM CONTRACTS is 41% not events contracts" was measured
    # about a section that had already been split.
    "AVAILABLE LIVE-DATA TOPICS (the clo",
    "ROUTING + SOURCING (you decide data",
    "GLOBAL CONTENT, SOURCING & COMPLETE",
    "LIVE DATA TOPICS",
    "STATE-DRIVEN UI, EDITABILITY & POWE",
    "WORKS-BUT-WRONG — semantic bugs NO "
  ]

  test "every doctrine section still reaches the model", %{catalog: c} do
    # Anchored to the START OF A (trimmed) LINE: a section title is its own
    # line in the assembled prompt. Matching anywhere would let a passing
    # mention elsewhere hide a deleted section — "DATA DISPLAY" appears four
    # times in the source and is a section title once. Trimming via
    # `catalog_lines/1` keeps this true whether or not the title is indented,
    # which it now is.
    lines = catalog_lines(c)

    missing =
      Enum.reject(@doctrine_sections, fn prefix ->
        Enum.any?(lines, &String.starts_with?(&1, prefix))
      end)

    assert missing == [],
           "doctrine sections missing from the :generate catalog: #{inspect(missing)}. " <>
             "If you removed one on purpose, delete it from @doctrine_sections in the same " <>
             "commit and say why — removing teaching is a product decision, not a tidy-up."
  end

  test "the generated blocks that are not doctrine sections are present too", %{catalog: c} do
    for block <- ["GENERATED COMPONENT PROP REFERENCE", "OUTPUT ECONOMY", "DATA MODELING DOCTRINE"] do
      assert String.contains?(c, block), "generated block '#{block}' is missing"
    end
  end

  # THE THIRD BRIDGE, added Sep 2026. A vote can settle the event's VENUE, the
  # one platform fact a page vote may write. Since Sep 25 2026 (owner) that
  # vote is the PlaceVote PRIMITIVE, not a poll pointer that "settles" – so a
  # compression pass that drops the PlaceVote block leaves the builder writing
  # the venue into a $state key nothing downstream reads, and a pass that
  # brings the old pointer back teaches a vote the platform cannot see.
  test "the poll bridge reaches the model", %{catalog: c} do
    assert String.contains?(c, "A VOTE ON WHERE IT HAPPENS IS NOT A POLL"),
           "the place vote's bridge is not in the assembled catalog"

    assert String.contains?(c, ~s|{"type":"PlaceVote","collection":"place_votes"|),
           "the PlaceVote example is not in the assembled catalog"

    refute String.contains?(c, ~s|"settles": "place"|),
           "the retired pointer bridge is still taught"

    # Still named: pages built before PlaceVote carry it (the checklist's
    # exemption).
    assert String.contains?(c, "__poll_lock__"),
           "the reserved intent older place votes fire is not in the assembled catalog"

    for intent <- Autogenesis.CapabilityRegistry.authorable_intents() do
      assert String.contains?(c, intent),
             "#{intent} may be authored by a page and the page is never told about it"
    end
  end

  # COMPONENT-CONTRACT-PLAN §3b: the pointer is a LIST of votes. The prose
  # must teach the list and never the old single map – a map the model copies
  # out of an example is refused by the validator.
  test "the poll pointer is taught as a list, and the lock names its vote", %{catalog: c} do
    assert String.contains?(c, ~s|"poll": [{"source"|), "the list shape of the poll pointer is not taught"
    refute Regex.match?(~r/"poll": \{"source"/, c), "an example still teaches the single-map poll pointer"
    # The place's lock-in is PlaceVote's own now (Sep 25 2026), so no page
    # is taught to draw one.
    refute String.contains?(c, ~s|{"option": "$item.id", "poll": "places"}|),
           "a page-drawn place lock-in is still taught"
  end

  # THE MEMORIES POINTER, added Sep 2026. Without it the platform can only ask
  # whether a page has any rows at all, so an event somebody photographed wears
  # generated artwork on the archive wall. The second assertion is the one that
  # matters: rollover CLEARS what the epochs block declares, so a builder that
  # is taught the pointer and not the rule will eventually delete an archive
  # once a round, silently, on the shape most likely to have one.
  test "the memories pointer reaches the model", %{catalog: c} do
    assert String.contains?(c, ~s|"memories": {"source"|),
           "the memories pointer is not in the assembled catalog"

    # A validator rejection costs a model call and a cold prefix, so the rule
    # that would cause one has to be taught before it can fire.
    assert String.contains?(c, ~s|NO "scopes" RULE ON IT EITHER|),
           "the model is not told that the memories source is everybody's"

    assert String.contains?(c, "NEVER PUT THE MEMORIES SOURCE IN THE"),
           "the builder is taught the pointer without the rule that keeps rollover from clearing it"

    # MEMORIES §2 — the platform owns the like on a declared memories row, so
    # a page putting its own react on the SAME rows gives one photograph two
    # counts that will never agree. Doctrine only: the link between a react and
    # the source it reacts to lives in a UI binding, not in a shape a validator
    # can read, so nothing enforces this but the text reaching the model.
    assert String.contains?(c, "AND DO NOT PUT YOUR OWN LIKES ON IT"),
           "the memories/react rule is not in the assembled catalog"
  end

  # VIRTUAL-PLAN §1/§4.1. The columns exist and the key list is generated from
  # EventContext, so the model would SEE `channel` and `join_url` in the
  # vocabulary and be taught nothing about either — including the floor, which
  # is the one rule that cannot be inferred from a key name.
  test "the channel axis and its floor reach the model", %{catalog: c} do
    assert String.contains?(c, "$context.event.channel"),
           "the channel is published but never taught"

    assert String.contains?(c, "$context.event.join_url"),
           "the join link is published but never taught"

    assert String.contains?(c, "join_locked"),
           "the model can bind the link but cannot say why it is empty"

    assert String.contains?(c, "NEVER seed a join link"),
           "the link is taught without the rule that stops a page publishing it"
  end

  # VIRTUAL-PLAN §M4. `mode_target` is the ONLY Rsvp target the page cannot
  # switch on — the platform asks because the event is hybrid — so a model
  # that is not told about it has no way to discover the split exists. And
  # the seats-not-answers line is the one thing that cannot be guessed from
  # the key names: a page that treats `in_person` as an answer count and puts
  # it beside a headcount is quietly wrong wherever anyone brings a plus-one.
  test "the hybrid split reaches the model, seats and all", %{catalog: c} do
    assert String.contains?(c, "mode_target"),
           "the platform mirrors the hybrid split into a page key nobody is taught"

    assert String.contains?(c, "SEATS, NOT ANSWERS"),
           "the split is taught without the rule that says what the numbers count"
  end

  # MULTIDAY-PLAN §3 (Sep 19 2026). The key list is generated from
  # EventContext, so the model would SEE `end_date` and `days` and be taught
  # nothing — and both trip exemplars used to keep the last day in their own
  # state, which is the one habit this teaching exists to break. The lifecycle
  # note's THE DAYS line rides the user turn and is pinned in
  # multiday_doctrine_test; this is the system-block half.
  test "the last day is taught as a platform fact, and a page copy is refused", %{catalog: c, topics: t} do
    assert String.contains?(c, "$context.event.end_date"),
           "the last day is published but never taught"

    assert String.contains?(c, "THE LAST DAY IS NOT ONE OF THEM"),
           "the builder is shown the end binding without the rule against seeding its own"

    # The weather topic's brief rides the TOPICS block, not the catalog.
    assert String.contains?(t, "EVERY day of an"),
           "the weather doctrine still teaches is_event_day as one day"

    assert String.contains?(c, "THE ITINERARY IS THE AGENDA"),
           "the itinerary rule left the catalog"

    # §4: the Rsvp prop is declared in @components, so the model sees its NAME
    # in the index; what it does and when to reach for it is only here.
    assert String.contains?(c, ~s|"days":true|) and String.contains?(c, "WHICH DAYS"),
           "per-day RSVP is declarable and never taught"
  end

  # SETTINGS-PLAN §1: the addressed page and its no-button rule were retired
  # with `addressed_to` (owner, Sep 27 2026). §4: chip-in is the platform's,
  # and the builder must know not to add a second way to pay the same money.
  test "chip-in is taught, and nothing still teaches the addressed page", %{catalog: c} do
    assert String.contains?(c, "THE COST PER PERSON IS THE PLATFORM'S") and
             String.contains?(c, "$context.event.payment"),
           "chip-in draws its own button on the Rsvp and the builder is never told"

    refute String.contains?(c, "addressed_to"), "a retired fact is still in the prompt"
  end

  # THE HOST GUARD, added Sep 2026. $context published `is_host` and called it
  # "the right gate for host controls" while the only write guards were
  # owner_only and a role list — so a co-host was shown buttons the server
  # refused. Two route-test agents found it independently, which is what a
  # doctrine gap looks like from the outside.
  test "host_only is taught beside owner_only", %{catalog: c} do
    assert String.contains?(c, "host_only"),
           "the host guard is enforced server-side and never taught"
  end

  # SESSIONS_TARGET, added Sep 2026. The per-session counts existed in the RSVP
  # payload and the block drew them, and a page could not say "4 are in for the
  # Nightcap" in its own words — the ONE number a per-session Rsvp owns had no
  # route while the four event-level ones did.
  test "a session's own count has a route, and the join that uses it", %{catalog: c} do
    assert String.contains?(c, "sessions_target"),
           "the only *_target a per-session Rsvp may carry is not in the catalog"

    assert String.contains?(c, "array_lookup_field"),
           "sessions_target is a LIST to be joined onto the page's own sessions; " <>
             "the join it is meant to be read through is not taught"
  end

  # THE OTHER THREE CONTRACTS from the same pass. Each closed a gap where the
  # capability existed and only the teaching was missing, so each is exactly
  # the kind of line a compression pass takes without noticing.
  test "the platform roster read, the night-of boundary and $event_date all reach the model",
       %{catalog: c} do
    assert String.contains?(c, "$rsvp.going"),
           "Settlement's members_source has no legal list without it, and the " <>
             "component is unbuildable on any page whose people are guests"

    assert String.contains?(c, "day_starts_at"),
           "a schedule that crosses midnight is two days without it"

    assert String.contains?(c, "$event_date"),
           "without it a run of show is dated from whenever the page first opened"

    # And the macro table it belongs to, which renders itself from SeedDates.
    for %{macro: m} <- Autogenesis.SeedDates.grammar() do
      assert String.contains?(c, m), "#{m} is published in the grammar and absent from the catalog"
    end
  end

  # SPAN, added Sep 2026 as the third prop the prose taught and the reference
  # denied — and RETIRED from the prompt Sep 12 2026. Its one live meaning was
  # "full" across a page's two auto-columns, and a page is one column at every
  # width now (kPageAutoColumns in ast_renderer.dart); the integer form only
  # ever sized cells of the retired Grid. The renderer still reads it so old
  # builds render, exactly like a retired component. So the contract inverts:
  # the prompt must not offer it, and no exemplar may still carry it, because
  # where prose and exemplars disagree the exemplars win.
  test "span is retired: not offered by the prompt, not carried by an exemplar", %{catalog: c} do
    refute String.contains?(c, "\"span\""),
           "span is retired (a page is one column at every width) and the prompt still offers it"

    offenders =
      for path <- Path.wildcard("priv/templates/*.json"),
          Autogenesis.SourceText.read!(path) =~ ~s("span"),
          do: Path.basename(path)

    # Negative control: the pattern must be able to match the shape it bans.
    assert ~s({"type": "Section", "span": "full"}) =~ ~s("span")
    assert offenders == [], "templates still carry span: #{inspect(offenders)}"
  end

  # THE ARGUMENT MENU, added Sep 2026. The names have been interpolated from a
  # table since the pipe was closed; the arguments were nowhere, so "date:full"
  # rendered a medium date and every check passed. A compression pass that
  # takes this block out has to delete this test on purpose.
  test "the formatter ARGUMENT table reaches the model", %{catalog: c} do
    for {name, shape, _note} <- ComponentReference.formatter_args(), shape != "(none)" do
      assert String.contains?(c, name <> shape) or String.contains?(c, name <> " " <> shape),
             "#{name}'s argument shape is not in the assembled catalog"
    end

    # The one that started it: the prompt used to teach a fourth date style.
    refute String.contains?(c, "short|medium|long|time")
  end

  # The DATE MACRO table, added Sep 2026 — the forms were documented, the SLOTS
  # were three hand-typed prose copies against three implementations, and they
  # disagreed. date_macro_test drives every cell against the code; this only
  # checks the model is still shown it.
  test "the date macro table reaches the model, with its slot columns", %{catalog: c} do
    for %{macro: macro} <- Autogenesis.SeedDates.grammar() do
      assert String.contains?(c, macro), "#{macro} is not in the assembled catalog"
    end

    for column <- ~w(SEED ACTION DERIVED BINDING) do
      assert String.contains?(c, column), "the #{column} column is not in the assembled catalog"
    end

    # The claim the table replaced: offsets were taught as the only seed-only
    # forms in prose that also called bare "$today" an exception, three times.
    refute String.contains?(c, "THESE ARE SEED-TIME ONLY")
  end

  # The FACET REGISTRY, added Sep 2026 — it was five hand-typed names against a
  # registry of twenty-two, so the builder was told a dozen real facets did not
  # exist. member_facets_test holds the generated answer against the code; this
  # only checks the model is still shown it.
  test "the member facet registry reaches the model", %{catalog: c} do
    for group <- Autogenesis.CapabilityPolicy.groups(),
        facets = Autogenesis.CapabilityPolicy.facets_in_group(group),
        facets != [],
        facet <- facets do
      assert String.contains?(c, facet), "facet #{facet} is not in the assembled catalog"
    end

    # The hand list it replaced. Matched as a CONTIGUOUS fragment of ONE line:
    # a multi-line pattern would be a refute that can never fail (the failure
    # mode this file already caught once in its own assertions), and that is
    # true regardless of indentation — a wrapped fragment carries the newline
    # AND whatever indent the next line starts with, neither of which a
    # hand-written pattern reproduces.
    refute String.contains?(c, "pronouns, timezone, locale")
  end

  # THE SEED RULE, added Sep 2026 alongside `SeedStrip`. The platform strips the
  # participation a page DECLARES; a name in a field nothing declares is
  # invisible to it and reaches every guest. So the mechanism only works if the
  # builder is still told what to declare — teaching and enforcement shipped
  # together, and a compression pass that takes one has to notice the other.
  # Contiguous single-line fragments, per the note above.
  # THE THIRD TIME THIS CLASS BIT (after `tone` on Badge/Callout/Chip and the
  # `empty` list): the doctrine teaches a prop in prose, @components does not
  # declare it, and the reference tells the model unlisted keys are "silently
  # ignored" — so a builder that trusts the reference drops a prop the renderer
  # honors, and one that trusts the prose is told it does not exist.
  # `disabled_when` is read by ast_renderer's _button and _listRow, and was
  # taught 17 times in doctrine prose while missing from Button's index line.
  test "a prop the renderer honors is declared where the model can see it", %{catalog: c} do
    lines = catalog_lines(c)

    for name <- ["Button", "ListRow"] do
      line = Enum.find(lines, "", &String.starts_with?(&1, name <> ": "))

      assert line =~ "disabled_when",
             "#{name} honors disabled_when in the renderer but the index the model " <>
               "reads does not list it, and the reference says unlisted keys are ignored"
    end
  end

  test "the seed rule reaches the model", %{catalog: c} do
    assert String.contains?(c, "SKELETON vs PARTICIPATION")
    assert String.contains?(c, "demo_rows")
  end

  # THE DRIFT THIS EXISTS TO STOP, and it happened for real (Sep 7 2026): two of
  # the five SUBJECT MODEL bullets were deleted from the doctrine while intake
  # went on classifying builds into them, `Build.valid_subject_models/0` went on
  # validating them, and SubjectModelValidator went on ENFORCING one of them.
  # A build declared `shared_device` then arrived with a note saying "apply the
  # shared_device rules from the SUBJECT MODEL section" — a section that no
  # longer defined it — and a validator waiting to reject the four shapes the
  # model would reach for by default. Every value the pipeline can DECLARE has
  # to be a value the doctrine TEACHES, or the declaration is a trap.
  test "every subject model the platform can declare is taught", %{catalog: c} do
    for sm <- Autogenesis.Sandbox.Build.valid_subject_models() do
      assert Regex.match?(~r/^\s*•\s#{Regex.escape(sm)}\s—/m, c),
             "subject model #{sm} is declarable (intake classifies it, the schema " <>
               "validates it) but has no bullet in the SUBJECT MODEL doctrine. " <>
               "A declared note pointing at a model the doctrine does not define " <>
               "leaves the builder guessing against whatever validators enforce it."
    end
  end

  # CROSS-EVENT DATA IS GONE (Sep 7 2026, the owner's rule: no event may read
  # another page's records). `app_data` was the only path that ever moved rows
  # between builds; `owner_apps` was reshaped into `owner_events`. Both are
  # deleted — the resolver and the topic validator refuse them — and this keeps the names
  # from ever reaching the model again.
  test "the retired cross-app topics are not offered to the builder", %{
    catalog: c,
    topics: t
  } do
    # BOTH blocks, because a topic lives in both: its NAME in the catalog's
    # "Available topics" line, its schema and brief in the topics block. The
    # first version of this test asserted the state-shape block against the
    # catalog and failed for the right reason — the block was never there to
    # find, and asserting against one artifact would have "passed" the day
    # somebody put app_data back into @topic_schemas.
    for {name, artifact} <- [{"catalog", c}, {"topics block", t}] do
      refute String.contains?(artifact, "app_data"),
             "app_data is retired from the taught topics but still reaches the builder " <>
               "(in the #{name})"

      refute String.contains?(artifact, "owner_apps"),
             "owner_apps was reshaped into owner_events but still reaches the builder " <>
               "(in the #{name})"

      refute String.contains?(artifact, "list_my_apps"),
             "the list_my_apps tool is gone; nothing should still route the model to it " <>
               "(in the #{name})"
    end

    assert String.contains?(c, "owner_events"),
           "owner_events is not named in the catalog's available-topics line"

    assert String.contains?(t, "OWNER EVENTS STATE SHAPE"),
           "owner_events has no state-shape block, so its row fields are guesswork"

    assert String.contains?(t, "The host's OTHER upcoming events they show people"),
           "owner_events has no why/when brief, so nothing tells the model when to reach for it"
  end

  # THE REPAIR CALL SENDS THE BUILD'S OWN PREFIX. Anthropic's cache is keyed on
  # the exact token prefix, so a repair that assembles a DIFFERENT catalog than
  # the call it is repairing writes a second ~160k-token prefix that nothing
  # ever reads back — at 1.25x the base rate, where a read is 0.1x. That was
  # true of every fix_code pass inside a fresh build, under a comment claiming
  # the opposite. What this pins is the PROPERTY, not the mode: byte-identity
  # with the catalog the build's first call already sent.
  test "a repair inside a build carries the prefix that build already wrote" do
    Process.put(:gen_mode, :generate)

    assert Autogenesis.AI.fix_catalog_mode() == :generate

    assert Autogenesis.AI.__prompt_catalog__(Autogenesis.AI.fix_catalog_mode()) ==
             Autogenesis.AI.__prompt_catalog__(:generate),
           "the fix lane's catalog is not byte-identical to the generate catalog, " <>
             "so the repair writes a cold prefix instead of reading the one the " <>
             "build already paid for"

    Process.put(:gen_mode, :evolve)
    assert Autogenesis.AI.fix_catalog_mode() == :evolve

    # Outside a build there is no prefix to share and :fix is still right.
    Process.delete(:gen_mode)
    assert Autogenesis.AI.fix_catalog_mode() == :fix

    # The shape of the bug this replaced, asserted so nobody "simplifies" the
    # selection back to a constant: :fix really is a different document. Only
    # meaningful while mode sectioning is on — with the kill switch flipped
    # every lane assembles the same string and the sharing is free anyway.
    if Application.get_env(:autogenesis, :doctrine_sectioning, true) do
      refute Autogenesis.AI.__prompt_catalog__(:fix) ==
               Autogenesis.AI.__prompt_catalog__(:generate)
    end
  end

  # ====================================================================
  # ROUTE TEST, round 3 (Sep 2026). Five agents fenced to the assembled
  # prompt and nothing else. Each ratchet below is a defect one of them hit
  # or a fix their build proved was needed; a compression pass has to remove
  # them on purpose.
  # ====================================================================

  # The DENORMALIZE recipe — the doctrine's own answer to the commonest
  # relational need — spelled the copied field "field" where both engines read
  # "bring", and 34 of 34 corpus uses say "bring". The server's derivation
  # falls through to :error on the wrong key, which DELETES the derived key, so
  # the whole bound List renders its empty state.
  test "the array_lookup_field examples all name the key the engines read", %{catalog: c} do
    refute String.contains?(c, ~s|"field":"name","as":|),
           "an array_lookup_field example still spells the copied field \"field\"; " <>
             "both engines match only \"bring\", and the wrong key deletes the derived key"
  end

  # Two props the prose MANDATES that the reference — which tells the model
  # "any other key is silently ignored" — did not declare. Sixth and seventh of
  # that class after tone, empty, span, disabled_when and expanded.
  test "navigate_to and present are declared, not just mandated in prose" do
    assert "navigate_to" in Autogenesis.ComponentReference.props("Button")
    assert "navigate_to" in Autogenesis.ComponentReference.props("ListRow")
    assert "present" in Autogenesis.ComponentReference.props("Page")
  end

  # A yes_no tally keys its counts by the ANSWER VALUE ("true"/"false") while
  # the host UI says Yes/No, and an option nobody has picked is absent from the
  # map entirely. Three of five agents hit it; two abandoned the yes_no this
  # doctrine prescribes to get a key they could name.
  test "the asks tally teaches the breakdown, not just counts", %{catalog: c} do
    assert String.contains?(c, "breakdown"),
           "the asks tally's bindable shape is not in the assembled catalog"
  end

  # array_streak was billed as THE streak primitive while being calendar-day
  # only, so no ladder or league could show a run of wins and an agent
  # hand-rolled the mutable counter the habit recipe forbids.
  test "the RESULT streak reaches the model, not just the habit one", %{catalog: c} do
    assert String.contains?(c, ~s|"by":"row"|),
           "array_streak's row form is not in the assembled catalog, so the only " <>
             "streak the builder knows about is the calendar-day one"
  end

  # own_guard was called at six write sites and not on array_set_field, which is
  # the write the doctrine's own rename recipe uses. Now that the executor
  # honours it, the doctrine has to say so or nobody declares it.
  test "the own-only rule names the write its own rename recipe uses", %{catalog: c} do
    assert String.contains?(c, "array_set_field when the rows live in a $state array") or
             String.contains?(c, "array_update / array_set_field"),
           "array_set_field is missing from the OWN-ONLY list"
  end

  # ====================================================================
  # ROUTE TEST, round 4 (Sep 2026). Same fence, five new occasions.
  # ====================================================================

  # The grammar line described something NARROWER than both engines implement,
  # while the corpus's commonest row test uses what it omitted.
  test "the expression grammar names the roots that actually resolve", %{catalog: c} do
    assert String.contains?(c, "$context.caller_id"),
           "the expression grammar still omits $context, which both engines resolve " <>
             "and 10 templates depend on"
  end

  # The platform reads this one, so a derived key is the normal answer — and the
  # worked example modelled a seeded counter, which desyncs on the first
  # corrected row.
  test "outcome_source is taught as a derived key", %{catalog: c} do
    assert String.contains?(c, "array_sum") and String.contains?(c, "outcome_source"),
           "the outcome_source passage no longer shows the sum it is meant to name"
  end

  # A needs_target binding is a dotted path, so a mis-cased key renders nothing
  # at all. The keys are a closed platform list; this pins the prose against it.
  test "every needs key the platform mirrors is spelled in the prompt", %{catalog: c} do
    keys =
      Autogenesis.Needs.vocabulary()
      |> Enum.map(& &1["key"])
      # "other" is in both groups and is a word the catalog uses everywhere, so
      # asserting on it would pass without meaning anything.
      |> Enum.reject(&(&1 == "other"))

    assert length(keys) > 10, "the vocabulary reader returned nothing recognisable"

    for key <- keys do
      assert String.contains?(c, key),
             "the needs key #{key} is mirrored into needs_target and never spelled in the prompt"
    end
  end

  test "the FileInput either-or replaced a requirement its own recipe broke" do
    assert {props, msg} = ComponentReference.either_or("FileInput")
    assert Enum.sort(props) == ["bind", "import_to"]
    assert is_binary(msg)

    refute "bind" in Map.get(Autogenesis.RequiredPropsValidator.required_props(), "FileInput", []),
           "an import-only FileInput has nothing to bind, and the doctrine's own " <>
             "RUNTIME DATA IMPORT recipe omits it"

    refute "bind" in ComponentReference.required_props("FileInput"),
           "the two tables must agree or the parity test says so next"
  end

  # The final checklist says every action_id must exist; a place vote built
  # before PlaceVote fires one that must NOT be declared.
  test "the checklist names its reserved-intent exemption", %{catalog: c} do
    assert String.contains?(c, "__poll_lock__") and
             String.contains?(c, ~s|must NOT appear in "actions"|),
           "the checklist still reads as forbidding the reserved intent the " <>
             "place-vote block tells the builder to fire"
  end
end
