defmodule Autogenesis.AI.Cost do
  @moduledoc """
  Per-generation token usage, pricing and the generation cost / validation-failure records.

  Split out of `Autogenesis.AI` (CLEANUP-PLAN, section 7). Plumbing only: the
  doctrine, every note and every other text the model receives stay in `ai.ex`.
  """

  require Logger

  # ====================================================================
  # COST TRACKING  (per-generation Anthropic token usage -> $)
  # ====================================================================
  # A single build/evolve makes MANY Claude calls (every tool-loop turn, the
  # forced-final turn, and each fix_code retry). Each call runs in the same Oban
  # job process, so we accumulate usage in the process dict and write ONE summed
  # `generation_costs` row when the generation finishes. build_app/evolve_code
  # call reset_usage/0 first and record_generation_cost/3 last.
  #
  # A FRESH BUILD SPENDS ON BOTH PROVIDERS — Cerebras runs generation and any
  # fix_code passes, Anthropic runs intake and the small-output edit lanes
  # (TargetedEdit, StructuralEdit) — so one flat rate applied to the summed
  # tokens would be wrong by the ratio between them (Claude output is ~15x
  # Cerebras). (Was stale: it described the pre-reversal split where Claude
  # generated. default_backend_for/1 has defaulted to :cerebras since.)
  # Usage is therefore accumulated PER BACKEND under "by" and priced separately;
  # see cost_micro_usd/1. The flat "in"/"out"/"cw"/"cr" totals stay for the
  # row's token columns, which are provider-agnostic.
  #
  # $ per 1,000,000 tokens. Update if Anthropic's rates change — historical rows
  # keep the cost they were priced at, since we apply this at write time.
  # These are Sonnet 5's STANDARD rates. Introductory pricing ($2 / $10 / $2.50 /
  # $0.20) runs through 2026-08-31, so until then this OVERSTATES spend by ~1.5x
  # and corrects itself on 2026-09-01. Overstating is the safe direction; set
  # :token_pricing_override if you want the intro rates reflected exactly.
  @token_pricing %{input: 3.0, output: 15.0, cache_write: 3.75, cache_read: 0.30}

  # $ per 1M tokens for the helper lanes (intake, the edit rungs, the words
  # pass, screening). These ran on Haiku and were priced at Haiku's $1/$5;
  # every call is on the platform model now (AI-DOOR-PLAN), so they are priced
  # at its rates – Provider.platform_pricing/0, the one price list. Applied at
  # write time like the other tables. Override with:
  #   config :autogenesis, :intake_pricing, %{input: _, output: _}

  # "by" holds the same five counters keyed by BACKEND (:claude / :cerebras), so
  # a generation that spanned both can be priced at each one's rates. Absent or
  # empty means "single backend" and cost_micro_usd/1 falls back to the flat
  # totals — which is what every row written before the split looks like.
  @empty_usage %{"in" => 0, "out" => 0, "cw" => 0, "cr" => 0, "calls" => 0, "by" => %{}}

  defp intake_pricing do
    base = Map.take(Autogenesis.AI.Provider.platform_pricing(), [:input, :output])

    case Application.get_env(:autogenesis, :intake_pricing) do
      %{} = override -> Map.merge(base, override)
      _ -> base
    end
  end

  # tokens × ($/Mtok) == micro-USD, exactly.
  defp intake_cost_micro_usd(%{in: i, out: o}) do
    p = intake_pricing()
    round(i * p.input + o * p.output)
  end

  @doc """
  One helper call's price in micro-USD, at the same rates as the intake lane
  (the platform model's). For helper calls that run OUTSIDE a generation
  (Autogenesis.Screening) and so have no `generation_costs` row to ride.
  """
  def helper_micro_usd(input_tokens, output_tokens)
      when is_integer(input_tokens) and is_integer(output_tokens),
      do: intake_cost_micro_usd(%{in: input_tokens, out: output_tokens})

  def helper_micro_usd(_, _), do: 0

  def reset_usage do
    Process.put(:gen_usage, @empty_usage)
    # Per-generation validation-failure log: one entry per failed pass, flushed
    # in record_generation_cost (where build_id is in scope). Empty list for
    # clean first-pass builds, which therefore write no row.
    Process.put(:gen_val_fails, [])
    # Whether finalize_ast circuit-broke to a fallback AST this generation — so a
    # build that "returned" but shipped the fallback is logged success=false, not
    # success=true. {stage, reason} captures WHY for the build_failures row.
    Process.put(:gen_fell_back, false)
    Process.put(:gen_fail_reason, nil)
    # Vision routing flag (set by call_cerebras_raw when images route to the
    # vision model) — reset so a reused worker can't mislabel the next build.
    Process.put(:gen_used_vision_model, false)
    # Per-task routing + intake/targeted state — reset so a reused worker
    # can't leak one build's lane/topics/usage into the next.
    Process.put(:gen_routed_model, nil)
    Process.put(:gen_build_model, nil)
    Process.put(:gen_topics, :all)
    Process.put(:gen_targeted, false)
    # Subject model (multiplayer topology). Like :gen_targeted, these are read
    # by Builds AFTER the AI call returns (to persist the declaration), so they
    # are reset at each generation's START, never deleted at the end.
    Process.put(:gen_subject_model, nil)
    Process.put(:gen_subject_model_changed, nil)
    Process.put(:gen_subject_model_source, nil)
    Process.put(:gen_subject_model_confident, nil)
    Process.put(:gen_clarify_asked, false)
    # Set by MemoriesPageRepair when this generation came back without its
    # Memories page and the platform added one; read by the funnel row below.
    Process.delete(:gen_memories_page_added)
    Process.delete(:gen_intake_usage)
    Process.delete(:gen_targeted_usage)
    Process.delete(:gen_structural_usage)
    Process.delete(:gen_scoped_usage)
    Process.delete(:gen_copy_usage)
    Process.delete(:gen_ideas_usage)
    # Reset (not delete) for the same reason as :gen_targeted: these are read
    # after the AI call returns, and a reused worker inheriting the previous
    # generation's rung would misattribute the exact thing they measure.
    # DELETE, don't put-nil: Process.get/2 returns its default only when the key
    # is ABSENT. Setting these to nil made `Process.get(:gen_rung, "full")`
    # return nil, so every full evolve recorded rung = NULL instead of "full" —
    # the ladder's headline column, silently empty on the most common row.
    Process.delete(:gen_rung)
    Process.delete(:gen_clone_slug)
    Process.delete(:gen_cost_kind)
    Process.delete(:gen_doctrine_withheld)
    Process.delete(:gen_first_pass_failures)
    Process.delete(:gen_first_pass_failures)
    Process.put(:gen_decline_class, nil)
    Process.put(:gen_decline_mode, nil)
    # Intake DECISION telemetry. Cleared to nil rather than left stale: a
    # reused worker inheriting the previous build's "routed" would misreport
    # the one case this exists to expose — a build that ran without intake.
    Process.put(:gen_intake_status, nil)
    Process.put(:gen_intake_research, [])
    Process.put(:gen_intake_ms, nil)
    Process.put(:gen_copy_ms, nil)
    Process.put(:gen_ideas_ms, nil)
    Process.put(:gen_intake_edit_scope, nil)
    # Exemplars are stamped by exemplar_block (generate mode only).
    Process.put(:gen_exemplars, [])
    Process.put(:gen_exemplar_source, nil)
    # Monotonic clock so the recorded wall-clock can't be skewed by a system
    # time adjustment mid-build.
    Process.put(:gen_started_at, System.monotonic_time(:millisecond))

    # Edit-Mode / analysis signals, all reset per generation so a reused Oban
    # worker process never leaks one build's values into the next:
    #   gen_theme_only   — this evolve applied via the theme-only splice path
    #   gen_fix_retries  — how many fix_code passes ran (0 = clean first pass)
    #   gen_recent_count — rolling-context depth sent this turn (0 on builds)
    #   gen_ast_bytes    — size of the produced AST (latency-vs-size analysis)
    Process.put(:gen_theme_only, false)
    Process.put(:gen_vibe, nil)
    Process.put(:gen_fix_retries, 0)
    Process.put(:gen_recent_count, 0)
    Process.put(:gen_ast_bytes, nil)
    # Suggestions (next-step chips) + changes (what-changed bubbles) the model
    # emits with the app; the orchestrator reads them after we return the AST.
    Process.put(:gen_suggestions, [])
    Process.put(:gen_changes, nil)
    # The builder's note to the host (owner, Sep 30 2026) – kept across a
    # fix_code pass in the same generation, which is asked for none.
    Process.put(:gen_note, [])
    Process.delete(:gen_word_overrides)
    Process.delete(:gen_desk)
    # Suggestion-origin telemetry: did this edit start from a tapped chip, and which.
    Process.put(:gen_from_suggestion, false)
    Process.put(:gen_suggestion_text, nil)
  end

  # Byte size of a produced AST (a JSON string), or nil when unavailable — so a
  # fallback/blank result records honestly rather than a misleading 0.
  defp ast_byte_size(ast) when is_binary(ast), do: byte_size(ast)
  defp ast_byte_size(_), do: nil

  # Stash the produced AST for the cost row (generation_costs.raw_code) in the
  # same breath as its byte size, so prompt AND result live on one queryable
  # row for EVERY lane. Non-binary results (declines/fallback tuples) skip.
  def stash_ast_telemetry(ast) do
    Process.put(:gen_ast_bytes, ast_byte_size(ast))
    if is_binary(ast), do: Process.put(:gen_final_ast, ast)
    ast
  end

  # Append one failed-pass entry to the per-process log. Called from
  # extract_json_ast at EVERY failed pass (each recursion level), so the full
  # retry-by-retry trail — categories AND the actual error strings — is
  # captured, not just the first pass. String keys so it serializes to jsonb.
  def track_validation_failure(entry) when is_map(entry) do
    Process.put(:gen_val_fails, [entry | Process.get(:gen_val_fails, [])])
  end

  # Pipe every Claude HTTP result through this — it sums the response's `usage`
  # block into the process accumulator and passes the result through untouched.
  def track_usage({:ok, %{status: 200, body: body}} = res) do
    u = Map.get(body, "usage") || %{}
    acc = Process.get(:gen_usage, @empty_usage)

    # FIRST main-lane turn for this build: durably record that the model has run
    # and been billed. Builds.handle_build_crash decides whether a crash is worth
    # retrying by asking "does a generation_costs row exist?" — but that row is
    # only written at the very END of the pipeline, so a crash anywhere in repair
    # or validation (which is where crashes actually happen) left no row, was
    # logged as a cheap "pre-generation" transient, and bought a full re-spend of
    # the model bill. Observed on build 364: two calls made, one recorded.
    # The process dictionary cannot carry this — the retry reraises into a fresh
    # Oban process — so the marker has to be durable. track_usage/1 is the right
    # choke point: it fires exactly once per successful MAIN-lane call (intake
    # and the targeted lane report through add_aux_usage/2 instead).
    if acc["calls"] == 0, do: mark_llm_spent()

    call = %{
      "in" => u["input_tokens"] || 0,
      "out" => u["output_tokens"] || 0,
      "cw" => u["cache_creation_input_tokens"] || 0,
      "cr" => u["cache_read_input_tokens"] || 0,
      "calls" => 1
    }

    # Which provider just answered. Read HERE, synchronously inside the call,
    # because the lane moves during a generation (a Claude build's fix_code
    # passes are Cerebras) and by the time the row is written it is back on the
    # build lane.
    backend = Autogenesis.AI.Provider.build_backend()

    # ONE LINE PER CALL.
    #
    # generation_costs sums every call of a build into a single row, and the
    # biggest line item in that row is cache WRITES — on the build that prompted
    # this, exactly 3.01x the measured catalog prefix across 3 calls, i.e. not
    # one of the three read the cache. A summed row cannot say WHICH call missed,
    # so a line worth ~62% of the bill had no per-call visibility at all. This is
    # the cheapest possible instrument: `[llm]` in the log, one line, per call.
    Logger.info(
      "[llm] call #{acc["calls"] + 1} #{backend} in=#{call["in"]} out=#{call["out"]} " <>
        "cache_write=#{call["cw"]} cache_read=#{call["cr"]} #{cache_verdict(call)}"
    )

    Process.put(
      :gen_usage,
      acc
      |> add_usage(call)
      |> Map.put("by", Map.update(acc["by"] || %{}, backend, call, &add_usage(&1, call)))
    )

    res
  end

  # What the two cache numbers MEAN, said in words, because the pair is easy to
  # read backwards: a write is the expensive one (1.25x input) and a read is the
  # cheap one (0.1x), so "wrote the whole prefix" on a call that should have hit
  # is the finding, not the healthy case.
  #
  # NOTE the aux lanes (intake, targeted) report through add_aux_usage/2, which
  # carries input/output ONLY — no cache fields — so intake's cache behaviour is
  # still unmeasured. Widening that is a schema change and its own decision.
  defp cache_verdict(%{"cw" => w, "cr" => r}) when w > 0 and r > 0,
    do: "(cache PARTIAL - read #{r}, rewrote #{w})"

  defp cache_verdict(%{"cw" => w}) when w > 0, do: "(cache MISS - wrote the whole prefix)"
  defp cache_verdict(%{"cr" => r}) when r > 0, do: "(cache hit)"
  defp cache_verdict(_), do: "(nothing cacheable)"

  defp add_usage(a, b) do
    Map.merge(a, %{
      "in" => a["in"] + b["in"],
      "out" => a["out"] + b["out"],
      "cw" => a["cw"] + b["cw"],
      "cr" => a["cr"] + b["cr"],
      "calls" => a["calls"] + b["calls"]
    })
  end

  def track_usage(other), do: other

  defp mark_llm_spent do
    case Process.get(:gen_self_build_id) do
      id when is_integer(id) ->
        Autogenesis.Sandbox.Store.put_quiet(id, "llm_spent", %{
          "at" => DateTime.utc_now() |> DateTime.to_iso8601()
        })

        :ok

      _ ->
        :ok
    end
  rescue
    # Never let bookkeeping break a generation that otherwise succeeded.
    _ -> :ok
  end

  # Tokens -> integer micro-dollars (millionths of a USD). input_tokens is the
  # NON-cached input; cache read/write are billed separately (cache reads are the
  # cheap line, which is exactly where the cached catalog pays off).
  # Each backend's slice is priced at ITS OWN rates and the slices are summed —
  # a fresh build that generated on Claude and repaired on Cerebras is two very
  # different rates over one token total, and flattening them would misreport
  # by roughly the ratio between the two.
  defp cost_micro_usd(u) do
    dollars =
      case u["by"] do
        by when is_map(by) and map_size(by) > 0 ->
          by |> Enum.map(fn {backend, slice} -> priced(backend, slice) end) |> Enum.sum()

        # Pre-split rows, and any caller that hands over bare totals: price the
        # whole thing at whatever lane is active, exactly as before.
        _ ->
          priced(Autogenesis.AI.Provider.build_backend(), u)
      end

    round(dollars * 1_000_000)
  end

  # Cerebras bills cached reads at the configured cached-input tier; cache
  # "writes" are already inside its non-cached input count, so they carry no
  # extra line — which is why there is no cw term here.
  defp priced(:cerebras, u) do
    pricing = Autogenesis.AI.Provider.cerebras_pricing()

    u["in"] / 1_000_000 * pricing.input +
      u["out"] / 1_000_000 * pricing.output +
      u["cr"] / 1_000_000 * pricing.cache_read
  end

  defp priced(_claude, u) do
    u["in"] / 1_000_000 * @token_pricing.input +
      u["out"] / 1_000_000 * @token_pricing.output +
      u["cw"] / 1_000_000 * @token_pricing.cache_write +
      u["cr"] / 1_000_000 * @token_pricing.cache_read
  end

  # Names the engine that GENERATED — read from :gen_mode explicitly rather
  # than the ambient lane, so a Cerebras fix_code pass inside a Claude build
  # can't relabel the whole row. When a generation spans both providers the
  # split lives in cost_micro_usd's per-backend pricing, not in this string.
  defp generation_model_name do
    cond do
      Autogenesis.AI.Provider.build_backend_for(Process.get(:gen_mode)) != :cerebras -> Autogenesis.AI.Provider.claude_model()
      # Set by call_cerebras_raw when an image-bearing turn routed to the
      # vision model, so cost rows attribute the right engine.
      Process.get(:gen_used_vision_model, false) -> "cerebras/" <> Autogenesis.AI.Provider.cerebras_vision_model()
      # A BUILD is attributed to the model that GENERATED it, not to whichever
      # model spoke last. fix_code runs on the edit lane and almost always runs,
      # so :gen_routed_model would file every zai-glm build under gpt-oss-120b.
      Process.get(:gen_mode) == :generate and is_binary(Process.get(:gen_build_model)) ->
        "cerebras/" <> Process.get(:gen_build_model)

      # Per-task routing: the lane call_cerebras_raw actually selected.
      true -> "cerebras/" <> (Process.get(:gen_routed_model) || Autogenesis.AI.Provider.cerebras_model())
    end
  end

  # gen_fail_reason's reason half is whatever shape the failing site had in
  # hand — a decline sentence (binary), an inspect'd transport error, or a
  # joined validator dump. The DB column is a string, and BuildFailure's cast
  # would silently reject a non-binary (changeset invalid → row lost), so
  # coerce here. Sliced to match BuildFailure's own 2000-char tidiness cap.
  defp fail_reason_to_string(nil), do: nil
  defp fail_reason_to_string(r) when is_binary(r), do: String.slice(r, 0, 2000)
  defp fail_reason_to_string(r), do: String.slice(inspect(r), 0, 2000)

  # Read the accumulated usage, price it, write one row, and clear the dict (so a
  # reused worker process starts clean). Logged even on failure — failed/fallback
  # builds still burned tokens.
  def record_generation_cost(build_id, kind, success) do
    u = Process.get(:gen_usage, @empty_usage)
    Process.delete(:gen_usage)

    # Haiku helper lanes — separate counters and pricing from the build-backend
    # usage above, and separate from EACH OTHER so the intake pass and the
    # targeted prop-splice can be costed independently.
    empty_aux = %{in: 0, out: 0, calls: 0}
    intake_aux = Process.get(:gen_intake_usage) || empty_aux
    targeted_aux = Process.get(:gen_targeted_usage) || empty_aux
    structural_aux = Process.get(:gen_structural_usage) || empty_aux
    scoped_aux = Process.get(:gen_scoped_usage) || empty_aux
    copy_aux = Process.get(:gen_copy_usage) || empty_aux
    ideas_aux = Process.get(:gen_ideas_usage) || empty_aux

    # Total wall-clock for the whole generation (all tool-loop turns + fix
    # retries). Pair with `calls` to get avg latency per round-trip, and GROUP BY
    # `model` to compare Haiku vs Sonnet vs Opus on speed AND cost AND success.
    started_at = Process.get(:gen_started_at)
    Process.delete(:gen_started_at)

    duration_ms =
      if is_integer(started_at),
        do: System.monotonic_time(:millisecond) - started_at,
        else: nil

    # The queryable "why" for a non-success row, ON the cost row itself.
    # build_failures keeps the long-form log, but the cost table is where
    # every analysis starts — a decline's reason (the user-facing sentence
    # intake wrote) was previously shown to the user once and then lived only
    # behind a join nobody remembered existed. Computed once here and shared
    # with the BuildFailure row below so the two can never disagree.
    {fail_stage, fail_reason} =
      if success do
        {nil, nil}
      else
        {stage, reason} = Process.get(:gen_fail_reason) || {"unknown", nil}
        {stage, fail_reason_to_string(reason)}
      end

    attrs = %{
      build_id: build_id,
      kind: kind,
      model: generation_model_name(),
      input_tokens: u["in"],
      output_tokens: u["out"],
      cache_write_tokens: u["cw"],
      cache_read_tokens: u["cr"],
      calls: u["calls"],
      cost_micro_usd: cost_micro_usd(u),
      duration_ms: duration_ms,
      success: success,
      exemplars: Process.get(:gen_exemplars, []),
      # How those exemplars were chosen — "intake"/"intake_partial" (semantic
      # routing) vs "keyword"/"mixed"/"random" (the fallback scorer). Query
      # this before trusting any exemplar-vs-quality correlation.
      exemplar_source: Process.get(:gen_exemplar_source),
      # Edit-Mode / analysis signals (see reset_usage). Read with defaults so a
      # missing reset never produces a nil where a number is expected.
      theme_only: Process.get(:gen_theme_only, false),
      fix_code_retries: Process.get(:gen_fix_retries, 0),
      recent_context_count: Process.get(:gen_recent_count, 0),
      ast_bytes: Process.get(:gen_ast_bytes),
      from_suggestion: Process.get(:gen_from_suggestion, false),
      # Which vibe preset landed (set by Vibes.expand_ast: the model's pick, a
      # "snap:<id>" for an off-contract theme, or "default:<id>") — the signal
      # for whether the generator actually spreads across the menu.
      vibe: Process.get(:gen_vibe),
      suggestion_text: Process.get(:gen_suggestion_text),
      # The user's actual words + the audience surface they targeted — the
      # queryable record for draft edits whose prompt otherwise
      # never landed in app_versions.
      prompt: Process.get(:gen_prompt),
      audience: Process.get(:gen_audience),
      raw_code: Process.get(:gen_final_ast),
      # Haiku helper lane telemetry, split by lane.
      intake_input_tokens: intake_aux.in,
      intake_output_tokens: intake_aux.out,
      intake_cost_micro_usd: intake_cost_micro_usd(intake_aux),
      intake_calls: intake_aux.calls,
      # What intake DECIDED. intake_topics is the one that matters: only these
      # schemas reach the build model, under an explicit "do NOT wire any other
      # topic", so a missing pick is a silently amputated feature that no
      # validator can catch. "*" = the full catalog (failed open / no intake).
      intake_status: Process.get(:gen_intake_status),
      intake_topics:
        case Process.get(:gen_topics, :all) do
          topics when is_list(topics) -> Enum.map(topics, &to_string/1)
          _ -> ["*"]
        end,
      intake_research: Process.get(:gen_intake_research, []),
      intake_ms: Process.get(:gen_intake_ms),
      copy_ms: Process.get(:gen_copy_ms),
      ideas_ms: Process.get(:gen_ideas_ms),
      # Evolve only: intake's targeted-vs-full classification (nil on builds /
      # legacy path). Pairs with `targeted` (what shipped) to expose the
      # splice lane's escalation rate.
      intake_edit_scope: Process.get(:gen_intake_edit_scope),
      # Failure attribution — nil on success rows. fail_stage "declined" +
      # fail_reason is the intake decline sentence; other stages mirror
      # build_failures (llm_error / validation_exhausted / json_exhausted /
      # fix_transport / api_error / unknown).
      fail_stage: fail_stage,
      fail_reason: fail_reason,
      targeted_input_tokens: targeted_aux.in,
      targeted_output_tokens: targeted_aux.out,
      targeted_cost_micro_usd: intake_cost_micro_usd(targeted_aux),
      targeted_calls: targeted_aux.calls,
      # Rungs 2 and 3, counted separately so "which rung is this spend" is
      # answerable. A row can carry BOTH when a lane escalated into the next.
      structural_input_tokens: structural_aux.in,
      structural_output_tokens: structural_aux.out,
      structural_cost_micro_usd: intake_cost_micro_usd(structural_aux),
      structural_calls: structural_aux.calls,
      scoped_input_tokens: scoped_aux.in,
      scoped_output_tokens: scoped_aux.out,
      scoped_cost_micro_usd: intake_cost_micro_usd(scoped_aux),
      scoped_calls: scoped_aux.calls,
      # ONE-PASS N5. On a COMPOSED build this is the only model spend on the
      # row besides intake\'s - the build columns above are all zero and
      # calls: 0 is literally true, which is the point of the front door and
      # was unreadable while this lane was discarded.
      copy_input_tokens: copy_aux.in,
      copy_output_tokens: copy_aux.out,
      copy_cost_micro_usd: intake_cost_micro_usd(copy_aux),
      copy_calls: copy_aux.calls,
      ideas_input_tokens: ideas_aux.in,
      ideas_output_tokens: ideas_aux.out,
      ideas_cost_micro_usd: intake_cost_micro_usd(ideas_aux),
      ideas_calls: ideas_aux.calls,
      # Which rung shipped. nil when the ladder was never involved: a fresh
      # BUILD is not on it, and a DECLINE ran no lane at all. Defaulting those
      # to "full" made `select rung, count(*)` count refusals and first builds
      # as full-lane evolves — inflating the exact number the ladder exists to
      # move. Set explicitly by each cheap lane on success, and by
      # do_full_evolve when the big model actually runs.
      rung: Process.get(:gen_rung),
      # GAP-PLAN C1: the exemplar a fresh build was cloned from and
      # personalized against (nil = generated from scratch).
      clone_slug: Process.get(:gen_clone_slug),
      # Declines only; nil otherwise.
      decline_class: Process.get(:gen_decline_class),
      # Validator categories that failed on the FIRST pass — i.e. what actually
      # invokes fix_code. [] = clean first pass.
      first_pass_failures: Process.get(:gen_first_pass_failures, []),
      # Which capability areas the relevance filter withheld from this call.
      # [] = filter ran and withheld nothing; the column is how you audit the
      # filter against outcomes instead of grepping logs.
      doctrine_withheld: Process.get(:gen_doctrine_withheld),
      # True when an evolve shipped via the targeted prop-splice lane (the
      # per-node Haiku editor) instead of a full regeneration.
      targeted: Process.get(:gen_targeted, false),
      # Subject-model decision telemetry — ask rate, guess agreement, and
      # source mix are the numbers that tune the clarification flow.
      subject_model: Process.get(:gen_subject_model),
      subject_model_source: Process.get(:gen_subject_model_source),
      subject_model_confident: Process.get(:gen_subject_model_confident),
      clarify_asked: Process.get(:gen_clarify_asked, false),
      inserted_at: DateTime.utc_now()
    }

    safe_insert(%Autogenesis.GenerationCost{}, attrs, "generation_cost")

    # Durable lifecycle fact + funnel event at the single choke point every
    # generation (build/evolve, success or failure) already passes through.
    gen_event = if success, do: "generation_succeeded", else: "generation_failed"
    owner_id = Process.get(:gen_owner_id)

    Autogenesis.BuildEvents.record(build_id, owner_id, gen_event, %{kind: kind})

    # `memories_page` (copied | gallery | drop) is there only when the model
    # left the Memories page out and the platform added it – how often the
    # doctrine's "every event has one" is missed, and what filled the gap.
    Autogenesis.Funnel.track(gen_event, %{
      user_id: if(is_integer(owner_id), do: owner_id),
      build_id: build_id,
      props:
        case Process.get(:gen_memories_page_added) do
          nil -> %{kind: kind}
          body -> %{kind: kind, memories_page: body}
        end
    })

    record_validation_failures(build_id, kind, success)

    # Long-form failure log (same stage/reason as the cost row's fail_stage/
    # fail_reason above — computed once, shared). Crashes are recorded
    # separately by Builds.handle_build_crash.
    unless success do
      Autogenesis.BuildFailure.record(%{
        build_id: build_id,
        kind: kind,
        stage: fail_stage,
        reason: fail_reason,
        model: generation_model_name()
      })
    end

    Process.delete(:gen_fell_back)
    Process.delete(:gen_fail_reason)
    Process.delete(:gen_used_vision_model)
    Process.delete(:gen_routed_model)
    Process.delete(:gen_build_model)
    Process.delete(:gen_topics)
    Process.delete(:gen_intake_status)
    Process.delete(:gen_intake_research)
    Process.delete(:gen_intake_ms)
    Process.delete(:gen_copy_ms)
    Process.delete(:gen_ideas_ms)
    Process.delete(:gen_intake_edit_scope)
    Process.delete(:gen_structural_usage)
    Process.delete(:gen_scoped_usage)
    Process.delete(:gen_copy_usage)
    Process.delete(:gen_ideas_usage)
    Process.delete(:gen_doctrine_withheld)
    Process.delete(:gen_first_pass_failures)
    Process.delete(:gen_decline_class)
    Process.delete(:gen_decline_mode)
    Process.delete(:gen_prompt)
    Process.delete(:gen_audience)
    # NOTE: :gen_targeted is deliberately NOT deleted here — Builds.run_evolution
    # reads it after evolve_code returns (to skip the suggestions overwrite on
    # the targeted lane). reset_usage sets it false at each generation's start.
    Process.delete(:gen_intake_usage)
    Process.delete(:gen_targeted_usage)
    Process.delete(:gen_theme_only)
    Process.delete(:gen_fix_retries)
    Process.delete(:gen_recent_count)
    Process.delete(:gen_ast_bytes)
    Process.delete(:gen_final_ast)
    Process.delete(:gen_from_suggestion)
    Process.delete(:gen_suggestion_text)

    :ok
  end

  # Flush the per-process validation-failure accumulator to its own table. Only
  # writes when the generation actually hit a failed pass (any: true) — clean
  # first-pass builds leave no row, so the table IS the fix_code-failure log.
  defp record_validation_failures(build_id, kind, success) do
    passes = (Process.get(:gen_val_fails) || []) |> Enum.reverse()
    Process.delete(:gen_val_fails)

    if passes == [] do
      :ok
    else
      # Convenience summary columns (fast GROUP BY) alongside the full per-pass
      # `passes` log. first_pass_categories = the categories of the retry-0 pass.
      first = Enum.find(passes, &(&1["retry"] == 0)) || hd(passes)

      attrs = %{
        build_id: build_id,
        kind: kind,
        model: generation_model_name(),
        first_pass_categories: Map.get(first, "categories", []),
        json_error: Enum.any?(passes, &(&1["json_error"] == true)),
        retries_used: passes |> Enum.map(&(&1["retry"] || 0)) |> Enum.max(),
        passes: passes,
        success: success,
        inserted_at: DateTime.utc_now()
      }

      safe_insert(%Autogenesis.BuildValidationFailure{}, attrs, "validation_failure")
    end
  end

  # Telemetry inserts must NEVER crash a build. Repo.insert RAISES on DB-level
  # errors (e.g. a drifted/missing column) rather than returning {:error, _}, so
  # a metrics write could take down a perfectly good generation. Swallow both the
  # {:error, changeset} and any raised exception — log and move on.
  # Takes the SCHEMA STRUCT + attrs and builds the changeset INSIDE the rescue:
  # `cast/3` raises on a field the schema does not declare, and when the
  # changeset was built by the caller (`|> changeset(attrs) |> safe_insert`)
  # that raise happened OUTSIDE this rescue and failed the whole generation
  # (build 492: the AST was done, the telemetry row killed it). Telemetry is
  # never allowed to fail a build.
  defp safe_insert(%mod{} = struct, attrs, label) when is_map(attrs) do
    case Autogenesis.Repo.insert(mod.changeset(struct, attrs)) do
      {:ok, _} -> :ok
      {:error, cs} -> Logger.warning("#{label} insert failed: #{inspect(cs)}")
    end
  rescue
    e -> Logger.warning("#{label} insert raised (telemetry ignored): #{Exception.message(e)}")
  end
end
