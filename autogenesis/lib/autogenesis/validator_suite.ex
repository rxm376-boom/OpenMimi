defmodule Autogenesis.ValidatorSuite do
  @moduledoc """
  THE validator battery — one declaration, two consumers.

  WHY THIS EXISTS. The battery was written out by hand in two places:
  `AI.finalize_ast/2` (12 slots, several with extra validators folded in) and
  `TargetedEdit.validation_error_set/1` (a flat list of 20). Nothing tied them
  together, so adding a validator to the generation path and forgetting the
  edit path left the splice lane silently unchecked — and that had already
  happened: `DerivationKindValidator` existed only in `finalize_ast`, so a
  targeted edit could introduce `"from": "array_map_to"` (a real ACTION name,
  not a derivation) and ship, with the derived key silently null forever.

  TWO CONSUMERS, TWO SHAPES, ONE LIST:

    * `run/1` — generation. Groups validators into the 12 error CATEGORIES the
      fix_code prompt is written against, and within a category runs them in
      order, stopping at the first failure. That ordering is deliberate and is
      about message quality, not speed: if `StateBindingValidator` already found
      an unknown `$state` root, `ProfilePrimitiveValidator`'s opinion about the
      same node is noise, and a fix prompt carrying both is a worse prompt.

    * `flat/1` — the targeted-edit lane. Runs EVERY validator independently,
      because that lane compares error SETS before and after a splice. Folding
      would hide a newly-introduced error behind a pre-existing one in the same
      category and let a regression through.

  Adding a validator means adding it here, once, and both lanes pick it up.
  """

  require Logger

  # {category, [{module, function}]} — first entry in a category is its
  # primary; the rest are folded behind it for `run/1`.
  @suite [
    {:expression,
     [
       {Autogenesis.ExpressionValidator, :validate_ast},
       # Expressions smuggled into UI bindings (ternary / string-concat /
       # method calls) render as literal junk. ExpressionValidator guards only
       # the action/derived layer.
       {Autogenesis.UiExpressionValidator, :validate}
     ]},
    {:integrity, [{Autogenesis.AstIntegrityValidator, :validate}]},
    {:component,
     [
       {Autogenesis.ComponentTypeValidator, :validate},
       # A platform part's slots (COMPONENT-CONTRACT-PLAN §4): only the names
       # its contract declares, and only display blocks inside them.
       {Autogenesis.PartSlotValidator, :validate},
       # Theme tokens, Card variants and icon names silently fall back when
       # unknown — wrong-but-not-crashing, so nothing else would catch them.
       {Autogenesis.ThemeTokenValidator, :validate},
       # Gesture traps (a tappable card nesting its own control) and swipe
       # actions with no visible affordance: render fine, feel broken.
       {Autogenesis.InteractionValidator, :validate}
     ]},
    {:topic, [{Autogenesis.TopicValidator, :validate}]},
    {:state_binding,
     [
       {Autogenesis.StateBindingValidator, :validate},
       # "The form does nothing" — an input writes a $local key nothing reads.
       {Autogenesis.BindingConsistencyValidator, :validate},
       # A state seed / derived key / action write colliding with the
       # runtime-owned "<ai target>_pending"/"_error" flags. Invisible to
       # StateBindingValidator by construction (it EXEMPTS those suffixes
       # from its must-be-written check), and a shadowing derived key kills
       # the failure Alert forever (build 133, "2048"). AstRepair strips the
       # declared collisions first; what reaches here is action WRITES.
       {Autogenesis.ReservedKeyValidator, :validate},
       # An input re-collecting a platform handle the registry already serves.
       {Autogenesis.ProfilePrimitiveValidator, :validate},
       # Non-member people-shapes: a local-player app crediting every player to
       # the one device identity, or a subject stamped as $context.caller_id.
       {Autogenesis.LocalPlayerValidator, :validate},
       {Autogenesis.SubjectModelValidator, :validate},
       # $item (or a declared iterator name) read outside an iteration: renders
       # blank, and nothing else catches it — StateBindingValidator deliberately
       # exempts non-$state roots. This module existed for a long time with NO
       # caller anywhere in the tree; it is wired here.
       {Autogenesis.ItemScopeValidator, :validate},
       # A derivation (or row template) reading a field NO writer produces. The
       # root exists, the binding is well-formed, the derivation kind is real —
       # so every check above passes while the value is nil forever, and a
       # missing NUMERIC field reads as 0, which is how a whole dashboard ships
       # frozen at zero with nothing failing. Folded LAST in this category: an
       # unknown root or an out-of-scope $item is the more fundamental error and
       # makes a better fix prompt on its own.
       {Autogenesis.RowFieldValidator, :validate},
       # The inverse of RowFieldValidator: not a missing FIELD on real rows,
       # but field-addressed ops aimed at an array that holds bare SCALARS
       # ("roster": ["u1","u2"]) — Map.get on a string matches nothing, so
       # the increment increments nobody and a lookup-join yields its default
       # ("Unknown cooked dinner") forever (shipped: build 434). Positive
       # scalar evidence only; unknown shapes are never flagged.
       {Autogenesis.ScalarRowValidator, :validate},
       # A roster of people nothing joins to, and a global unique_by under a
       # per-person rollup. Both render perfectly and are only findable by
       # using the app as a second person. Folded LAST: it reasons about whole
       # populations, so it is only worth reporting once the individual
       # bindings above are known good — a roster that looks orphaned because
       # its join field was mistyped is better described by RowFieldValidator.
       {Autogenesis.PopulationCoherenceValidator, :validate}
     ]},
    {:tab,
     [
       {Autogenesis.TabIntegrityValidator, :validate},
       {Autogenesis.SettingsSectionValidator, :validate}
     ]},
    {:required_props, [{Autogenesis.RequiredPropsValidator, :validate}]},
    {:filter, [{Autogenesis.FilterIntegrityValidator, :validate}]},
    {:schedule, [{Autogenesis.ScheduleValidator, :validate}]},
    {:trigger_field, [{Autogenesis.TriggerFieldValidator, :validate}]},
    {:app_data,
     [
       # Collection ops checked against the collection's declared shape
       # (top-level "schemas") — a mistyped field on an insert/query is stored-
       # but-never-read or matches-nothing, both invisible at runtime. Only
       # collections that declare a schema are checked, so this can never
       # fail an app that predates the declaration.
       {Autogenesis.CollectionViews, :validate},
       {Autogenesis.CollectionShapeValidator, :validate},
       # The per-occurrence "epochs" declaration on recurring pages (events
       # pivot): every named key/collection must resolve, because rollover
       # ACTS on the names — a typo means last round's data survives the
       # reset while nothing looks wrong. Pages without the block pass
       # untouched.
       {Autogenesis.EpochValidator, :validate},
       # The "pulse" headline template (events pivot): it renders on the home
       # rail OUTSIDE the page's error boundary, so a broken token is a
       # glitchy row in someone's daily view with no edit affordance near it.
       {Autogenesis.PulseValidator, :validate},
       # The "goal_target" declaration (STATS-PLAN §2.1): the one key the
       # platform writes the host's finish line into. Unseeded or non-numeric
       # fails SILENTLY — a progress bar against nothing — which is why the
       # `goal` lifecycle used to tell the builder to bake its own copy.
       {Autogenesis.GoalTargetValidator, :validate},
       # The "pitch" declaration (FACTS-HANDOFF §2): the state key holding the
       # event's one line, read by the invite and the link preview OUTSIDE the
       # page. A key that is not seeded reads nothing and the share text
       # quietly falls back to the platform's own sentence — a failure you find
       # out about from a group chat, never from the event.
       {Autogenesis.PitchValidator, :validate},
       # The "agenda" schedule pointer (the itinerary is the Agenda): read by
       # the d0 push, the brief and the .ics OUTSIDE the page, so a wrong
       # field name would silently give an empty schedule everywhere.
       {Autogenesis.AgendaValidator, :validate},
       # The "claims" bring-list pointer (SKELETON §1): read by the brief, the
       # unclaimed blast, coverage and the d1 push OUTSIDE the page. The
       # heuristics it replaces failed SILENTLY on potluck and gift-exchange,
       # which is exactly the failure a build-time check exists to stop.
       {Autogenesis.ClaimsValidator, :validate},
       # The "memories" pointer: what the event left behind. Read by the
       # archive tile and the contribution nudge OUTSIDE the page — same
       # no-error-boundary argument as the two above, and the same failure
       # mode, which is that nothing looks broken. A tile just wears the
       # artwork and a nudge asks for photos that are already there.
       {Autogenesis.MemoriesValidator, :validate},
       # The "poll" vote pointer (SKELETON §4): read-only, one vote shape,
       # never declared over a DatePoll (whose rows the platform owns).
       {Autogenesis.PollValidator, :validate},
       # The DatePoll component itself: the platform draws it, hangs the vote
       # and the owner's lock-in under it, and gives it NO built-in "add a
       # date" — so a poll whose page never authored one welds the host to the
       # candidates the model guessed, and one with no candidates and no
       # "empty" renders as blank space. Same argument as the poll pointer's
       # lock check directly above, one component along.
       {Autogenesis.DatePollValidator, :validate},
       # The PlaceVote component (Sep 25 2026): one per event, because the
       # event has one place and every reader of the vote reads the first.
       {Autogenesis.PlaceVoteValidator, :validate},
     # ASKS-PLAN §1: the Rsvp's "asks" declaration. Asks.normalize_questions/1
     # is total by design (a bad question is dropped, never raised), so
     # without this a host would think they were asking something nobody is
     # ever shown. Here is where that gets said out loud.
     {Autogenesis.AsksValidator, :validate},
       # Placeholder rows seeded into "state". Folded LAST in this category: a
       # malformed data shape is the more fundamental error and makes the better
       # fix prompt, and fabricated rows are a QUALITY failure — the app runs, it
       # just opens full of strangers. Prose alone lost this one for a long time
       # (the exemplars carry demo rows and the model imitates what it sees), so
       # it needs a validator to be real.
       {Autogenesis.DemoDataValidator, :validate}
     ]},
    {:action_shape,
     [
       {Autogenesis.ActionShapeValidator, :validate},
       # A derived key whose `from` is not a real derivation is never written
       # and both engines fail soft, so the key silently stays null — the same
       # class of error as an unknown action type, hence the same category.
       {Autogenesis.DerivationKindValidator, :validate},
       # The action a component fires must read the payload that component
       # actually sends (ComponentReference.action_payloads/0) — a mismatched
       # $action_payload key resolves nil forever with no error anywhere, the
       # same silent-miss class. Folded LAST: a malformed action shape or an
       # unknown derivation is the more fundamental error and makes a better
       # fix prompt on its own.
       {Autogenesis.PayloadContractValidator, :validate}
     ]}
  ]

  @doc "The declaration itself — for parity tests and tooling."
  def suite, do: @suite

  @doc "The 12 error categories, in prompt order."
  def categories, do: Enum.map(@suite, fn {cat, _} -> cat end)

  @doc """
  Generation lane. Returns `%{category => :ok | {:error, term}}` with every
  category present, folding within a category (stop at the first failure).
  """
  def run(ast) do
    Map.new(@suite, fn {cat, members} -> {cat, run_folded(members, ast, cat)} end)
  end

  @doc """
  Targeted-edit lane. Every validator run independently; result flattened to a
  comparable MapSet of "category|error" strings.

  A crash is recorded as its own deterministic marker rather than being
  swallowed: crashing on BOTH sides of a splice cancels out, while crashing
  only on the edited side is correctly counted as a new error and escalates.
  """
  def flat(ast) do
    @suite
    |> Enum.flat_map(fn {_cat, members} -> members end)
    |> Enum.flat_map(fn {mod, fun} ->
      cat = short_name(mod)

      case safe_apply(mod, fun, ast, cat) do
        :ok -> []
        {:error, errs} when is_list(errs) -> Enum.map(errs, &"#{cat}|#{inspect(&1)}")
        other -> ["#{cat}|#{inspect(other)}"]
      end
    end)
    |> MapSet.new()
  end

  defp run_folded([], _ast, _cat), do: :ok

  defp run_folded([{mod, fun} | rest], ast, cat) do
    case safe_apply(mod, fun, ast, cat) do
      :ok -> run_folded(rest, ast, cat)
      failure -> failure
    end
  end

  # A validator crash must never take the build down — that is the whole point
  # of collect_validation_errors/12 being total on the generation side. Same
  # discipline here, one layer earlier and for both lanes.
  defp safe_apply(mod, fun, ast, cat) do
    apply(mod, fun, [ast])
  rescue
    e ->
      Logger.error("[validator_suite] #{inspect(mod)}.#{fun} crashed: #{inspect(e)}")
      {:error, ["#{cat} validator crashed"]}
  end

  # Autogenesis.StateBindingValidator -> "state_binding"
  defp short_name(mod) do
    mod
    |> Module.split()
    |> List.last()
    |> String.replace_suffix("Validator", "")
    |> Macro.underscore()
  end
end
