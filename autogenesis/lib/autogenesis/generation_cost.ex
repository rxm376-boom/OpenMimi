defmodule Autogenesis.GenerationCost do
  @moduledoc """
  One row per generation event (a build or an evolve) recording the Anthropic
  API token usage and derived dollar cost for that whole event.

  A single build/evolve makes SEVERAL Claude calls — every tool-loop turn, the
  forced-final turn, and every `fix_code` retry. `AI` accumulates the usage from
  all of them in the per-process `:gen_usage` dict and writes one summed row here
  when the generation finishes (success OR failure — failed/fallback builds still
  burned tokens, so they're logged too, with `success: false`).

  Money is stored as an integer in `cost_micro_usd` (millionths of a US dollar,
  so $0.0234 == 23_400) to avoid floats. Pricing lives in `AI` and is applied at
  write time, so historical rows keep the cost they were actually billed at even
  if Anthropic's rates later change.

  Read it with plain SQL, e.g. total spend per build:
      SELECT build_id, SUM(cost_micro_usd) FROM generation_costs GROUP BY build_id;
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :id, autogenerate: true}

  schema "generation_costs" do
    field :build_id, :integer
    field :kind, :string
    field :model, :string
    field :input_tokens, :integer, default: 0
    field :output_tokens, :integer, default: 0
    field :cache_write_tokens, :integer, default: 0
    field :cache_read_tokens, :integer, default: 0
    field :calls, :integer, default: 0
    field :cost_micro_usd, :integer, default: 0
    # Total wall-clock for the generation (ms); nil if timing was unavailable.
    field :duration_ms, :integer
    field :success, :boolean, default: true
    # Template slugs injected as exemplars (generate mode; [] for evolve) —
    # lets exemplar choice be correlated with success/cost/quality later.
    field :exemplars, {:array, :string}, default: []
    # HOW those exemplars were chosen: "intake" / "intake_partial" (the intake
    # router picked them semantically, the only lane that works for a request
    # not written in English) vs "keyword" / "mixed" / "random" (the fallback
    # scorer), or "profile". "random" means nothing matched and both picks were
    # arbitrary — without this column such a build reads exactly like a
    # well-routed one, which is why exemplar quality was never measurable.
    field :exemplar_source, :string
    # --- Edit Mode / conversational-evolve analysis signals ---
    # True when an evolve applied via the theme-only splice path (a look-only
    # change): the model returned just a theme object, spliced into the existing
    # AST. Lets the theme-vs-structural split be queried directly.
    field :theme_only, :boolean, default: false
    # How many fix_code repair passes ran (0 = clean first pass). Stamped on
    # EVERY row so repair depth is available without joining the failure table.
    field :fix_code_retries, :integer, default: 0
    # Rolling-context depth sent this turn (prior Edit Mode instructions; 0 on a
    # fresh build). Pairs with duration_ms to study multi-turn editing.
    field :recent_context_count, :integer, default: 0
    # Byte size of the produced AST; nil when unavailable. duration_ms vs this is
    # how you see where the "seconds not minutes" feel degrades by app size.
    field :ast_bytes, :integer
    # Acceptance signal: the owner undid this change right after making it, and
    # how long it survived before the undo. reverted defaults false; the ms stays
    # nil until (and unless) a revert lands.
    field :reverted, :boolean, default: false
    field :reverted_within_ms, :integer
    # Did this edit start from a tapped suggestion chip, and which one. Lets us
    # watch chip uptake AND whether chip-originated edits get kept vs reverted
    # (the anti-laziness signal: suggestions that read like core features).
    field :from_suggestion, :boolean, default: false
    field :suggestion_text, :string
    # The vibe preset this generation landed on ("<id>", "snap:<id>", or
    # "default:<id>"); nil for evolves that didn't touch the look.
    field :vibe, :string
    # The user's actual words for this generation (truncated) — previously a
    # draft-session edit's prompt was recorded NOWHERE queryable (the cost row
    # had no text and the published version row said "Published edits").
    field :prompt, :string
    # The audience surface the generation targeted (internal|private|external);
    # nil for ordinary apps.
    field :audience, :string
    # The produced AST (JSON string) — pairs with prompt so a draft-lane edit
    # (whose result never lands in app_versions until publish) stays queryable.
    field :raw_code, :string
    # --- helper lanes (intake pass + targeted edits/fixes) ---
    # Token usage and cost of the SEPARATE Anthropic helper calls that ran for
    # this generation: the intake triage and any targeted prop-splice calls.
    # Once Haiku; the platform model since AI-DOOR-PLAN. Priced independently
    # of the build backend (see Cost's intake_pricing/0).
    field :intake_input_tokens, :integer, default: 0
    field :intake_output_tokens, :integer, default: 0
    field :intake_cost_micro_usd, :integer, default: 0
    field :intake_calls, :integer, default: 0
    # --- What intake actually DECIDED (not just what it cost) ---
    # The cost of the pass was measurable long before any of its decisions
    # were, which made the highest-leverage question — "is intake routing
    # well?" — unanswerable.
    #
    # "routed"      intake ran and returned a decision
    # "failed_open" intake errored/timed out; the build got the FULL catalog
    #               via the legacy path. Costs and behaves differently, and was
    #               previously indistinguishable from a routed build.
    # "disabled"    the intake pass is switched off
    # "declined"    intake refused the request; no generation ran
    field :intake_status, :string
    # The live-data topics intake selected — THE consequential decision. Only
    # these schemas reach the build model, under an explicit "do NOT wire any
    # other topic", so an omission silently amputates a feature and no
    # validator can catch it (an app that doesn't fetch weather is still a
    # valid app). ["*"] means the full set (failed open / no intake).
    field :intake_topics, {:array, :string}, default: []
    # The research tools intake ordered to run before generation
    # (fetch_wikipedia / fetch_web_search / list_my_apps), so research volume
    # can be correlated with build quality and latency.
    field :intake_research, {:array, :string}, default: []
    # Wall-clock of the intake call alone. duration_ms covers the whole build,
    # so intake latency — the thing paid on EVERY build before a single
    # generation token — had no measurement.
    field :intake_ms, :integer
    # The targeted prop-splice lane, counted separately from intake. Sharing
    # one counter made both unanswerable — a row with intake_* spend could not
    # be attributed to the triage pass or to the per-node editor.
    field :targeted_input_tokens, :integer, default: 0
    field :targeted_output_tokens, :integer, default: 0
    field :targeted_cost_micro_usd, :integer, default: 0
    field :targeted_calls, :integer, default: 0
    # True when an evolve shipped via the targeted prop-splice lane (a Haiku
    # per-node edit + deterministic splice) instead of a full regeneration.
    field :targeted, :boolean, default: false
    # --- The rest of the edit ladder, each lane counted on its own ---
    # Rung 2 (StructuralEdit): nid-addressed op batches — delete/move/restyle/
    # insert-from-palette. Rung 3 (ScopedEdit): an added region plus its
    # state/actions/derived. Separate counters for the same reason intake and
    # targeted are separate: one shared column makes "which rung is this spend"
    # unanswerable, and the whole point of the ladder is to watch traffic move
    # down it.
    field :structural_input_tokens, :integer, default: 0
    field :structural_output_tokens, :integer, default: 0
    field :structural_cost_micro_usd, :integer, default: 0
    field :structural_calls, :integer, default: 0
    field :scoped_input_tokens, :integer, default: 0
    field :scoped_output_tokens, :integer, default: 0
    field :scoped_cost_micro_usd, :integer, default: 0
    field :scoped_calls, :integer, default: 0
    # ONE-PASS N5 (the copy pass) — the words on a composed page, and the words
    # on a block added to it later. Its own columns and not intake's, though
    # both run on the fast model: the case for composing rather than generating
    # rests on intake being ~237 output tokens, and pooling a ~30-string copy
    # map into that column would make the number unreadable. Same reason
    # structural and scoped are not one column.
    field :copy_input_tokens, :integer, default: 0
    field :copy_output_tokens, :integer, default: 0
    field :copy_cost_micro_usd, :integer, default: 0
    field :copy_calls, :integer, default: 0
    # IDEAS (Sep 23 2026) – `IdeasPass`, beside the copy pass on a new event:
    # which catalog ideas fit it, its theme, and the themed media ideas.
    field :ideas_input_tokens, :integer, default: 0
    field :ideas_output_tokens, :integer, default: 0
    field :ideas_cost_micro_usd, :integer, default: 0
    field :ideas_calls, :integer, default: 0
    # LLM-CALLS-PLAN B (Sep 25 2026): how long each of a new event's two
    # passes took. The page is handed over when BOTH are done, so these say
    # which one the host waited on. nil: the pass did not run, or (ideas)
    # was still running when the build stopped waiting.
    field :copy_ms, :integer
    field :ideas_ms, :integer
    # WHICH RUNG ACTUALLY SHIPPED: "targeted" | "structural" | "scoped" |
    # "full" | "rehaul". `targeted` (the boolean above) predates the ladder and
    # can only say "a cheap lane did it"; this says which one. Pairs with
    # intake_edit_scope the same way: intake_edit_scope "structural" + rung
    # "full" means the lane was entered and ESCALATED, which is the number the
    # EDIT SCOPE policy is tuned against.
    field :rung, :string
    # Declines only. intake_edit_scope answers "what lane"; this answers "what
    # KIND of refusal": gibberish | out_of_scope | unsafe | unclassified.
    # fail_reason already carries the sentence; without the class there is no
    # way to group declines and sample them for false positives — and a false
    # decline is the one failure mode this system cannot otherwise see.
    field :decline_class, :string
    # Capability areas the doctrine relevance filter WITHHELD from this call.
    # [] = the filter ran and kept everything; a non-empty list is a deliberate
    # narrowing whose only failure mode is silent — the model never learns a
    # feature exists, builds a worse version, and every validator passes. This
    # column exists so that narrowing can be audited against what shipped.
    field :doctrine_withheld, {:array, :string}, default: []
    # Validator categories that failed on the first pass — what invoked
    # fix_code. [] = clean. Every category listed here survived ~70 AstRepair
    # steps, so it is either a judgment call or a repair gap; ranked by
    # frequency this is the triage queue for the most expensive lane.
    field :first_pass_failures, {:array, :string}, default: []
    # --- Subject-model (multiplayer topology) decision telemetry ---
    # The topology this generation ran under (solo | shared_device |
    # own_devices | open_guests | roster_managed); nil = never classified
    # (legacy path).
    field :subject_model, :string
    # WHERE the value came from — the column that tunes the clarification flow:
    #   "answer"  the user tapped a chip on the question sheet
    #   "timeout" the 20s fallback proceeded with intake's best guess
    #   "stored"  a previously persisted declaration (resumes, evolves)
    #   "intake"  intake classified confidently, no question asked
    #   "none"    nothing classified (legacy / intake omitted the field)
    # If "answer" rows rarely disagree with intake's guess, the question isn't
    # earning its pause — raise the confidence bar. If "timeout" dominates
    # "answer", the window is friction rather than a question.
    field :subject_model_source, :string
    # Intake's own confidence on this run (nil when intake didn't run or the
    # value was pre-declared and merely echoed).
    field :subject_model_confident, :boolean
    # True when this generation was RESUMED from a clarification pause (either
    # path: answered or timed out) — the ask-rate numerator.
    field :clarify_asked, :boolean, default: false
    # Intake's targeted-vs-full classification on an evolve; nil for builds and
    # the legacy path. Pairs with `targeted` (what actually SHIPPED):
    # intake_edit_scope "targeted" + targeted false = the splice ESCALATED —
    # the wasted-round-trip rate the EDIT SCOPE intake policy is tuned
    # against, previously unmeasurable because only the outcome was recorded.
    field :intake_edit_scope, :string
    # --- Failure attribution (success=false rows only; nil otherwise) ---
    # WHY the generation failed, on the row every analysis starts from.
    # Same stage/reason as build_failures (which stays the long-form log —
    # both are written from one computation in AI.record_generation_cost):
    #   "declined"             intake refused; fail_reason is the user-facing
    #                          sentence the router wrote. Previously shown to
    #                          the user once and queryable only via a join to
    #                          build_failures that no cost analysis made —
    #                          e.g. the "cute photo taker" false decline was
    #                          undiagnosable from this table alone.
    #   "llm_error"            the model/transport errored
    #   "validation_exhausted" fix_code circuit breaker (first 3 errors)
    #   "json_exhausted"       unparseable JSON after 3 passes
    #   "fix_transport"        fix-lane transport failure (shippable check ran)
    #   "api_error" / "unknown"
    field :fail_stage, :string
    field :fail_reason, :string
    # --- GAP-PLAN C: the generation floor (migration 20260902120000) ---
    # These three were in @fields and the migration but never declared here,
    # so Ecto raised `unknown field :clone_slug given to cast` on the FIRST
    # clone-lane build (CLICKTHROUGH step 1) — after the AST had been generated.
    field :clone_slug, :string
    field :floor_capture_key, :string
    field :floor_grade, :string
    field :inserted_at, :utc_datetime_usec
  end

  @fields ~w(build_id kind model input_tokens output_tokens cache_write_tokens
             cache_read_tokens calls cost_micro_usd duration_ms success exemplars
             exemplar_source
             theme_only fix_code_retries recent_context_count ast_bytes
             reverted reverted_within_ms from_suggestion suggestion_text vibe
             intake_input_tokens intake_output_tokens intake_cost_micro_usd
             intake_calls intake_status intake_topics intake_research intake_ms copy_ms ideas_ms
             targeted_input_tokens targeted_output_tokens
             targeted_cost_micro_usd targeted_calls
             targeted subject_model subject_model_source subject_model_confident
             clarify_asked intake_edit_scope fail_stage fail_reason
             structural_input_tokens structural_output_tokens
             structural_cost_micro_usd structural_calls
             scoped_input_tokens scoped_output_tokens
             scoped_cost_micro_usd scoped_calls
             copy_input_tokens copy_output_tokens
             copy_cost_micro_usd copy_calls
             ideas_input_tokens ideas_output_tokens
             ideas_cost_micro_usd ideas_calls
             rung decline_class doctrine_withheld first_pass_failures
             prompt audience raw_code inserted_at
             clone_slug floor_capture_key floor_grade)a

  def changeset(cost, attrs) do
    cost
    |> cast(attrs, @fields)
    |> validate_required([:kind, :calls, :cost_micro_usd, :success, :inserted_at])
  end
end
