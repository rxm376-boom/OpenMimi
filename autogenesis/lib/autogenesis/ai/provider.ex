defmodule Autogenesis.AI.Provider do
  @moduledoc """
  Which model and backend a call goes to, and how it gets there: the per-lane engine switch, reasoning effort and temperature probes, per-task model routing, the Anthropic Messages API and the Cerebras (OpenAI-shape) adapter.

  Split out of `Autogenesis.AI` (CLEANUP-PLAN, section 7). Plumbing only: the
  doctrine, every note and every other text the model receives stay in `ai.ex`.
  """

  require Logger
  @timeout 1000_000

  @claude_endpoint "https://api.anthropic.com/v1/messages"
  # Dateless alias (the 4.6 generation onward): a pinned snapshot, not an
  # evergreen pointer, so this string does not silently drift under us.
  # Max output is 128k; @claude_max_tokens stays well under it.
  #
  # ONE MODEL FOR THE WHOLE PLATFORM (owner, Sep 22 2026 – AI-DOOR-PLAN):
  # "a sonnet level intelligence across the platform." Every Anthropic call –
  # the builder, intake, the edit rungs, Ask Mimi, the alert translators,
  # screening, the answer matcher – reads platform_model/0. There used to be
  # five per-lane settings, each with its own Haiku default in code, and a
  # lane nobody remembered to configure (the answer matcher) silently ran on
  # Haiku while every other one ran on Sonnet. One setting, and no second
  # default anywhere, is what makes that impossible.
  # Override: config :autogenesis, :platform_model.
  @platform_model "claude-sonnet-5"
  @claude_version "2023-06-01"
  @claude_max_tokens 40000

  # ====================================================================
  # BUILD ENGINE SWITCH — generation on Claude, edits on Cerebras
  # ====================================================================
  # The backend is chosen PER LANE. @default_lane_backend is :cerebras and
  # config/config.exs names the one exception:
  #
  #     :generate (a FRESH build)          -> Claude   (claude_model/0, Sonnet 5)
  #     :evolve, :fix, everything else     -> Cerebras (@cerebras_model, gpt-oss-120b)
  #
  # HISTORY, because this has now reversed twice and the reasons on both sides
  # are real. :generate runs on Claude for one argument: the first build is the
  # only call where quality compounds — it fixes the data model, the screens,
  # and every doctrine choice the evolves afterward inherit, so a weaker first
  # build is not a slower app, it is a worse app forever. Against that,
  # ~3000 tok/s is the reason Cerebras is here at all, and a fresh build is the
  # longest single wait in the product: it is the call where the speed
  # difference is most visible to the person watching. Generation sat on
  # @cerebras_build_model (zai-glm-4.7) for that reason and has been moved back.
  #
  # WHAT THE MOVE BACK BUYS, i.e. what glm cost while it held this lane:
  #   • glm returned two empty turns in a row and lost build 392. Off the
  #     Cerebras lane that failure mode is gone; the mitigation stays wired
  #     anyway (run_single_shot/4's last envelope attempt switches family to
  #     @cerebras_model, guarded by cerebras_lane? so it no-ops here).
  #   • glm's reasoning-effort knob is inert (@effort_inert_families), so
  #     "medium" was a request, not a bound.
  #   • PROMPT CACHING IS BACK on the generate lane. catalog_for(:generate, …)
  #     is a byte-identical ~4.5k-line prefix on every fresh build and Anthropic
  #     gives it a cache-read discount that Cerebras does not, so the per-build
  #     input cost is nothing like the sticker token rate. Watch
  #     generation_costs rather than assuming either direction.
  #   • VISION follows the lane, so a fresh build from a screenshot reads it
  #     natively again instead of routing to Gemma. An image-bearing EVOLVE
  #     still goes to @cerebras_vision_model.
  #   • fix_code still routes by :gen_lane, so a SONNET build REPAIRS on gpt-oss
  #     — a cold cross-provider prefix, traded for the ~15x output-speed
  #     difference on a full document re-print. Add `fix: :claude` to
  #     :build_backend_lanes if repairs start damaging Sonnet's data model.
  #     Deliberate: fix_code re-emits the whole document and gpt-oss is the
  #     1M-TPM lane.
  #
  # WHY FIX_CODE IS AN EDIT LANE. fix_code hands the model the WHOLE AST and
  # takes a whole AST back ("Output ONLY the corrected, complete, valid JSON"),
  # so its cost is a full re-emission — the single most latency-expensive shape
  # there is. Paying Claude's token rate for a complete re-print of a document
  # Claude just wrote, to change a prop, is the worst trade in the pipeline.
  # The PATCH lane is different and stays where it is: TargetedEdit splices
  # individual props on Haiku and never re-emits the document.
  #
  # OVERRIDE — one line still forces every lane, in either direction:
  #
  #     config :autogenesis, :build_backend, :claude     # revert: all on Claude
  #     config :autogenesis, :build_backend, :cerebras   # pin the default
  #
  # To move ONLY generation back without touching the edit lanes, leave
  # :build_backend unset and put the model back per-task instead:
  #
  #     config :autogenesis, :cerebras_build_model, "gpt-oss-120b"
  #
  # There is still NO automatic cross-provider fallback: a Cerebras failure
  # retries on Cerebras, and a Claude failure retries on Claude.
  #
  # VISION follows the lane, so with generation on Cerebras EVERY image-bearing
  # request — fresh build or evolve — routes to @cerebras_vision_model (Gemma),
  # detected per-call in call_cerebras_raw and sticky for the conversation.
  # This is the one capability the switch genuinely gives up: Claude read
  # screenshots and mockups natively and Gemma is a weaker reader. If
  # build-from-a-screenshot regresses, that is the cause, and
  # `:build_backend, :claude` is the revert.
  @cerebras_endpoint "https://api.cerebras.ai/v1/chat/completions"
  # gpt-oss-120b: Cerebras's PRODUCTION model (~3000 tok/s), reasoning-capable
  # with a controllable `reasoning_effort` that it actually OBEYS (see
  # @effort_inert_families). It backs the EVOLVE lane and every fix_code pass —
  # INCLUDING the fix passes of a build zai-glm generated, since fix_code routes
  # by :gen_lane, not by which model produced the AST. It is also the envelope
  # fallback: run_single_shot/4's last attempt switches a stalled glm build onto
  # this model rather than failing.
  # Effective value comes from config :autogenesis, :cerebras_model — keep that
  # in sync with this default.
  @cerebras_model "gpt-oss-120b"

  # VISION MODEL — BOTH text lanes are text-only (zai-glm and gpt-oss), so any
  # request whose conversation carries an image routes to Gemma on Cerebras.
  # With generation on Cerebras this now covers fresh builds too, which is the
  # one real capability cost of the switch: Claude read screenshots natively.
  # The whole conversation sticks to the vision model (images ride along on
  # every tool-loop turn), so a build never switches models mid-conversation.
  # Override: config :autogenesis, :cerebras_vision_model / CEREBRAS_VISION_MODEL.
  @cerebras_vision_model "gemma-4-31b"

  # Completion budget (reasoning + visible output share this one budget,
  # reasoning-first). MUST NOT exceed the model's max-output ceiling or the API
  # rejects/clamps: gpt-oss-120b caps at 32k (free) / 40k (PAID). Set to 40k to
  # give HIGH-effort reasoning room ALONGSIDE the AST — at high effort thinking
  # can be several thousand tokens, and starving it truncates/empties the AST.
  # NOTE: 40k requires the paid (Developer) tier; drop to 32k if you run on free.
  # Override with: config :autogenesis, :cerebras_max_completion_tokens, <n>
  @cerebras_max_completion 40_000

  # ====================================================================
  # REASONING EFFORT — per model FAMILY, with a runtime capability probe.
  #
  # Effort used to be one global value sent only to gpt-oss, because the build
  # lane (zai-glm) was believed not to take the knob. That left fresh builds —
  # the most important call the platform makes — with no way to bound thinking
  # at all, and the failure is expensive: an empty turn at finish_reason
  # "length" burns the entire 40k completion budget on reasoning and emits
  # nothing, then escalates to another model and pays a second time.
  #
  # So each family gets its own setting, and GLM now asks for "medium":
  #   gpt-oss  -> :cerebras_reasoning_effort        (unchanged; nil = don't send)
  #   zai-glm  -> :cerebras_build_reasoning_effort  (default "medium")
  #   gemma    -> never (vision lane, no knob)
  #
  # SAFETY: a model that rejects the parameter would 400 EVERY fresh build, so
  # support is learned rather than assumed. The first 400 that names the
  # parameter marks the family unsupported in :persistent_term and the request
  # is retried once without it; from then on nothing is sent. Worst case is one
  # wasted round-trip per boot, versus a permanently broken build lane.
  # ====================================================================
  @glm_default_reasoning_effort "medium"

  # Declared HERE, above reasoning_effort_for/1's first use of it — a module
  # attribute read before its own definition inlines as nil, which would send
  # no effort at all on the fix lane instead of lowering it.
  @fix_default_reasoning_effort "medium"

  # Families that ACCEPT reasoning_effort without measurably obeying it. This is
  # a different fact from reasoning_unsupported?/1 (which means "the provider
  # 400s the parameter"): here the request succeeds, the knob is honored on
  # paper, and the model thinks just as hard anyway. Only the empty-turn retry
  # consults this — a family listed here still SENDS its configured effort on
  # the first attempt, it just can't use "lower the effort" as its recovery.
  @effort_inert_families ~w(glm)

  # ====================================================================
  # TEMPERATURE — removed from the Claude 5 generation
  # ====================================================================
  # Sonnet 5 does not warn about the parameter, it 400s the request:
  #
  #     "`temperature` is deprecated for this model."  (invalid_request_error)
  #
  # so a payload carrying it fails EVERY call, not just some. Handled the same
  # way reasoning_effort support is: a static list for what we already know,
  # plus a learned backstop so the next model to drop it costs one round trip
  # instead of a permanently broken lane. Belt and braces on purpose — the
  # static list alone would break on an unlisted model, and learning alone
  # would burn a request on every boot for a model we already know about.
  #
  # These models sample at their own default, so dropping the parameter does
  # NOT make generation deterministic — see run_single_shot, which no longer
  # relies on nudging temperature to make a re-roll differ.
  @temperature_free ~w(claude-sonnet-5 claude-opus-5 claude-haiku-5)

  # $ per 1M tokens — gpt-oss-120b (Cerebras production rates). Cerebras prefix-
  # caches for SPEED but does NOT discount cached tokens: cached and fresh input
  # bill at the same standard input rate, so cache_read == input, and cache
  # "writes" are a SUBSET of billed input (no surcharge). Override with:
  #   config :autogenesis, :cerebras_pricing, %{input: _, output: _, cache_read: _}
  # (Previous values 2.25/2.75 were GLM-4.7's — every cost row before this
  # overstated gpt-oss spend by ~6x on input and ~3.7x on output.)
  @cerebras_pricing %{input: 0.35, output: 0.75, cache_read: 0.35}

  # THE DEFAULT, NOT THE WHOLE ANSWER. This attribute is the fallback for a
  # lane that :build_backend_lanes does not name — and config/config.exs names
  # :generate, so a fresh build is on Claude and the shipped split is:
  #
  #     :generate -> :claude   (claude_model/0, Sonnet 5)
  #     :evolve   -> :cerebras (@cerebras_model, gpt-oss-120b)
  #     :fix      -> :cerebras (@cerebras_model, gpt-oss-120b)
  #
  # Do not read this line alone and conclude "everything is on Cerebras" — that
  # is the mistake the comment sitting here used to invite. The reasoning for
  # the split is at the BUILD ENGINE SWITCH block above; the knob is in
  # config.exs; @cerebras_build_model (zai-glm) is now unreached unless
  # :generate is pointed back at :cerebras.
  #
  # `config :autogenesis, :build_backend, :claude` (or :cerebras) puts EVERY
  # lane on one provider in one line and beats this map — that is the panic
  # switch, in either direction. INTAKE IS NOT AFFECTED by any of this: it goes
  # through tool_call/4, which posts to the Anthropic endpoint with
  # intake_model/0 and never consults build_backend/0.
  #
  # PER-LANE OVERRIDE. This function has always taken a lane and ignored it.
  # It now honours a per-lane map so a single lane can move providers without
  # the global panic switch:
  #
  #     config :autogenesis, :build_backend_lanes, %{generate: :claude}
  #
  # Unlisted lanes fall through to @default_lane_backend. The lane is
  # :generate | :evolve | :fix (see current_lane/0). Routing by lane is
  # routing by OUTPUT SIZE — every lane that reaches here re-emits a whole
  # document, which is why the default is the fast provider; the small-output
  # lanes (intake, TargetedEdit, StructuralEdit) never call this at all and sit
  # on Anthropic by construction.
  @default_lane_backend :cerebras

  # ====================================================================
  # PER-TASK MODEL ROUTING — Cerebras rate limits are PER MODEL (org-level),
  # so splitting the lanes multiplies the org's usable token budget:
  #   • EVOLVES, and EVERY fix_code pass (including a Sonnet build's) →
  #     gpt-oss-120b (the 1M-TPM lane; edits are the volume driver).
  #   • FRESH BUILDS → also gpt-oss-120b, and ONLY IF :generate is routed back
  #     to Cerebras at all. It is not, by default: :build_backend_lanes puts
  #     :generate on :claude, so cerebras_model_for(:generate) is normally
  #     UNREACHED — the one thing that still reaches it is the global panic
  #     switch (`:build_backend, :cerebras`), which beats the per-lane map.
  #
  #     THAT IS WHY THIS IS NO LONGER zai-glm-4.7. Cerebras RETIRED that model;
  #     a request naming it now fails at the provider, and there is no
  #     cross-provider fallback here (a Cerebras failure retries on Cerebras).
  #     Leaving the retired id as the default would have meant the panic switch
  #     — the one lever whose entire job is "restore service in one line" —
  #     silently routing every fresh build to a model that does not exist.
  #
  #     The cost of pointing both lanes at one model is real and known: Cerebras
  #     rate limits are per model at org level, so generate and evolve now
  #     compete for the same bucket instead of splitting it. That trade is only
  #     paid while the panic switch is on, and surviving beats rate-limit
  #     headroom. If a replacement build model appears, name it in
  #     :cerebras_build_model rather than re-editing this attribute.
  #   • Image-bearing requests of EITHER kind → the vision model (detected
  #     per-call in call_cerebras_raw; sticks for the whole conversation).
  # The lane is read from current_lane/0 — :gen_lane if fix_code pinned one,
  # else :gen_mode. That is what moves a fresh build's REPAIR onto the edit
  # model: fix_code re-emits the whole AST, so it is an edit by cost shape even
  # when it happens inside a build. It does mean a Claude-built AST repairs on
  # a cold Cerebras prefix — a deliberate trade of cache warmth for the ~15x
  # output-speed difference on a full document re-print.
  # ====================================================================
  # Was "zai-glm-4.7" until Cerebras retired it — see the block above before
  # putting any glm id back here. The GLM machinery elsewhere in this module
  # (glm_model?/1, @glm_default_reasoning_effort, @effort_inert_families, the
  # /nothink + chat_template_kwargs empty-turn retry) is deliberately LEFT IN
  # PLACE: it is all keyed on the model string, so it is inert while no glm
  # model is named, and deleting it would mean re-deriving three separate
  # failure modes the next time a glm-family model is worth trying.
  @cerebras_build_model "gpt-oss-120b"

  def cerebras_vision_model do
    Application.get_env(:autogenesis, :cerebras_vision_model) ||
      System.get_env("CEREBRAS_VISION_MODEL") ||
      @cerebras_vision_model
  end

  defp cerebras_max_completion do
    Application.get_env(:autogenesis, :cerebras_max_completion_tokens) ||
      @cerebras_max_completion
  end

  defp reasoning_effort_for(model) when is_binary(model) do
    cond do
      reasoning_unsupported?(model) ->
        nil

      # The FIX lane gets its own effort. gpt-oss runs at "high" for authoring,
      # but fix_code must print a COMPLETE AST inside the same 40k budget it
      # reasons in — overrun it and the turn comes back at finish_reason
      # "length" with zero content, which is precisely how build 392 died. A
      # repair is a bounded edit; the budget belongs to the document.
      String.starts_with?(model, "gpt-oss") and current_lane() == :fix ->
        Application.get_env(
          :autogenesis,
          :cerebras_fix_reasoning_effort,
          @fix_default_reasoning_effort
        )

      String.starts_with?(model, "gpt-oss") ->
        Application.get_env(:autogenesis, :cerebras_reasoning_effort)

      glm_model?(model) ->
        Application.get_env(
          :autogenesis,
          :cerebras_build_reasoning_effort,
          @glm_default_reasoning_effort
        )

      true ->
        nil
    end
  end

  defp reasoning_effort_for(_), do: nil

  defp glm_model?(model),
    do: String.starts_with?(model, "zai-glm") or String.starts_with?(model, "glm")

  defp effort_inert?(model) when is_binary(model),
    do: reasoning_family(model) in @effort_inert_families

  defp effort_inert?(_), do: false

  def temperature_supported?(model) when is_binary(model) do
    not (Enum.any?(@temperature_free, &String.starts_with?(model, &1)) or
           :persistent_term.get({Autogenesis.AI, :no_temperature, model}, false))
  end

  def temperature_supported?(_model), do: true

  def put_temperature(payload, temperature) do
    if temperature_supported?(payload["model"]),
      do: Map.put(payload, "temperature", temperature),
      else: payload
  end

  defp temperature_rejected?(body) do
    case get_in(body, ["error", "message"]) do
      msg when is_binary(msg) -> String.contains?(String.downcase(msg), "temperature")
      _ -> false
    end
  end

  @doc """
  EVERY MODEL REQUEST LEAVES THROUGH HERE (Sep 30 2026). A test that reaches
  a real model with no fixture – the whole-page rewrite is not a `tool_call`,
  so `:tool_call_fixture` never catches it – used to make a real, paid call
  on every run: one test did, every time the suite ran, and nothing failed.
  With `:live_model_calls` false (config/test.exs) the request is refused,
  answered as a failed call, and recorded with where it came from;
  test_helper fails the run and names it.
  """
  @model_fixtures Application.compile_env(:autogenesis, :allow_model_fixtures, false)
  def model_post(url, opts) do
    case @model_fixtures && Application.get_env(:autogenesis, :model_http_fixture) do
      fixture when is_function(fixture, 2) -> fixture.(url, opts)
      _ -> post_live(url, opts)
    end
  end

  defp post_live(url, opts) do
    if Application.get_env(:autogenesis, :live_model_calls, true) do
      Req.post(url, opts)
    else
      {:current_stacktrace, [_ | frames]} = Process.info(self(), :current_stacktrace)
      from = frames |> Enum.take(8) |> Exception.format_stacktrace()
      Logger.error("LIVE MODEL CALL BLOCKED – a test reached a real model with no fixture:\n" <> from)
      Application.put_env(:autogenesis, :live_model_calls_blocked, [from | Application.get_env(:autogenesis, :live_model_calls_blocked, [])])
      {:error, %RuntimeError{message: "live model calls are off in tests"}}
    end
  end

  # Every Anthropic request goes through here so the learned backstop covers
  # all of them, not just the two build-lane call sites.
  def anthropic_post(payload, headers) do
    # Choke point, not just a call-site convention: strip here as well, so a
    # payload assembled somewhere that forgot put_temperature/2 still cannot
    # 400 on a model that dropped the parameter.
    payload =
      if temperature_supported?(payload["model"]),
        do: payload,
        else: Map.delete(payload, "temperature")

    post = fn body ->
      model_post(@claude_endpoint,
        headers: headers,
        json: body,
        receive_timeout: @timeout,
        retry: :transient,
        max_retries: 3
      )
    end

    case post.(payload) do
      {:ok, %{status: 400, body: body}} = rejected ->
        if Map.has_key?(payload, "temperature") and temperature_rejected?(body) do
          model = payload["model"]
          :persistent_term.put({Autogenesis.AI, :no_temperature, model}, true)

          Logger.warning(
            "Anthropic rejected `temperature` on #{model} — retrying without it, " <>
              "and not sending it again this boot. Add the prefix to " <>
              "@temperature_free to skip this round trip on the next start."
          )

          post.(Map.delete(payload, "temperature"))
        else
          rejected
        end

      result ->
        result
    end
  end

  # A model FAMILY that has been observed rejecting reasoning_effort.
  defp reasoning_family(model) when is_binary(model) do
    cond do
      String.starts_with?(model, "gpt-oss") -> "gpt-oss"
      glm_model?(model) -> "glm"
      true -> model
    end
  end

  defp reasoning_unsupported?(model),
    do: :persistent_term.get({Autogenesis.AI, :no_reasoning, reasoning_family(model)}, false)

  defp mark_reasoning_unsupported(model) do
    :persistent_term.put({Autogenesis.AI, :no_reasoning, reasoning_family(model)}, true)
  end

  # chat_template_kwargs support (the empty-turn retry's structured
  # thinking-off switch), learned per family — mirrors :no_reasoning.
  defp template_kwargs_unsupported?(model),
    do: :persistent_term.get({Autogenesis.AI, :no_template_kwargs, reasoning_family(model)}, false)

  defp mark_template_kwargs_unsupported(model) do
    :persistent_term.put({Autogenesis.AI, :no_template_kwargs, reasoning_family(model)}, true)
  end

  # Does a 400 body look like the provider objecting to reasoning_effort?
  defp reasoning_param_rejected?(body) do
    text = if is_binary(body), do: body, else: inspect(body)
    String.contains?(String.downcase(text), "reasoning")
  end

  def cerebras_pricing do
    case Application.get_env(:autogenesis, :cerebras_pricing) do
      %{} = override -> Map.merge(@cerebras_pricing, override)
      _ -> @cerebras_pricing
    end
  end

  # The lane currently executing. :gen_lane is the finer signal — fix_code sets
  # it to :fix for the duration of its call so a repair inside a Claude-built
  # generation still routes to Cerebras. :gen_mode is the coarse one, set once
  # by build_app/evolve_code. Neither set (a helper call outside a generation)
  # falls through to the edit lane, which is the cheap one.
  defp current_lane, do: Process.get(:gen_lane) || Process.get(:gen_mode)

  # Run `fun` with the lane pinned, then put the dictionary back exactly as it
  # was — including "was not set", which is NOT the same as "set to nil" for a
  # later Process.get/1 default. Restored in an after so a raise inside the
  # call cannot leave the process stuck on the wrong lane for the next build.
  def in_lane(lane, fun) do
    previous = Process.get(:gen_lane)
    Process.put(:gen_lane, lane)

    try do
      fun.()
    after
      if previous == nil, do: Process.delete(:gen_lane), else: Process.put(:gen_lane, previous)
    end
  end

  def build_backend, do: build_backend_for(current_lane())

  # An explicit :build_backend forces EVERY lane, in either direction; that is
  # the panic switch, and it has to beat the per-lane defaults or it isn't one.
  def build_backend_for(lane) do
    forced_build_backend() || per_job_backend() || default_backend_for(lane)
  end

  # MANAGER-PLAN §3: a manager-originated evolve (the "add" the host
  # approved, or the sweep's auto-add) is a BACKGROUND change on a live page
  # nobody is waiting for, so it takes the careful model regardless of the
  # lane's fast default. Set per job by Builds.run_evolution from the job
  # args (Process-local, so it never leaks into the next job).
  defp per_job_backend do
    case Process.get(:gen_backend_override) do
      :claude -> :claude
      :cerebras -> :cerebras
      _ -> nil
    end
  end

  defp forced_build_backend do
    case Application.get_env(:autogenesis, :build_backend) ||
           System.get_env("BUILD_BACKEND") do
      :claude -> :claude
      "claude" -> :claude
      :cerebras -> :cerebras
      "cerebras" -> :cerebras
      _ -> nil
    end
  end

  defp default_backend_for(lane) do
    case Application.get_env(:autogenesis, :build_backend_lanes) do
      %{} = lanes -> Map.get(lanes, lane, @default_lane_backend)
      _ -> @default_lane_backend
    end
  end

  defp cerebras_api_key do
    Application.get_env(:autogenesis, :cerebras_api_key) || System.get_env("CEREBRAS_API_KEY") ||
      raise "Missing Cerebras API key: set :autogenesis, :cerebras_api_key or CEREBRAS_API_KEY"
  end

  def cerebras_model do
    Application.get_env(:autogenesis, :cerebras_model) ||
      System.get_env("CEREBRAS_MODEL") ||
      @cerebras_model
  end

  defp cerebras_model_for(:generate) do
    Application.get_env(:autogenesis, :cerebras_build_model) ||
      System.get_env("CEREBRAS_BUILD_MODEL") ||
      @cerebras_build_model
  end

  # Evolves — and any call with no gen_mode set — keep the existing
  # :cerebras_model config chain (gpt-oss-120b by default).
  defp cerebras_model_for(_evolve_or_unknown) do
    Application.get_env(:autogenesis, :cerebras_evolve_model) ||
      System.get_env("CEREBRAS_EVOLVE_MODEL") ||
      cerebras_model()
  end

  # ====================================================================
  # CLAUDE API  (cache-structured)
  # ====================================================================
  # Anthropic Messages API. The `system` field is a LIST of blocks; we mark the
  # large static block with cache_control so it is written once and re-read at
  # ~10% input cost on subsequent builds within the cache TTL.
  #
  # CACHE BOUNDARY — the single most important design decision at scale
  # (20+ templates, 10+ APIs):
  #   • CACHED block = the static catalog: the universal AST prompt + EVERY
  #     topic schema + EVERY template/routing rule. Identical on every build.
  #     As the catalog grows, this block grows — but caching makes its size
  #     nearly free after the first call, which is exactly what makes folding
  #     routing into generation viable at scale.
  #   • UNCACHED tail = per-build dynamic context: the user's prompt, device
  #     location, any pre-fetched search/wiki data. This MUST stay out of the
  #     cached block or it poisons the cache (cache key = exact prefix bytes).
  #
  # call_claude/3 takes a system that is either a plain string (auto-wrapped as
  # one cached block) or an explicit list of %{text, cache?} blocks.

  def call_claude(system, user_message, opts) do
    temperature = Keyword.get(opts, :temperature, 0.2)

    if build_backend() == :cerebras do
      call_cerebras_raw(
        system,
        [%{"role" => "user", "content" => user_message}],
        temperature,
        tools: false
      )
    else
      call_claude_anthropic(system, user_message, temperature)
    end
  end

  # ---- CLAUDE (Anthropic Messages API) — kept intact: flip-back + fallback ----
  defp call_claude_anthropic(system, user_message, temperature) do
    payload =
      %{
        "model" => claude_model(),
        "max_tokens" => @claude_max_tokens,
        "system" => build_system_blocks(system),
        "messages" => [
          %{"role" => "user", "content" => user_message}
        ]
      }
      |> put_temperature(temperature)

    headers = [
      {"x-api-key", claude_api_key()},
      {"anthropic-version", @claude_version}
    ]

    payload
    |> anthropic_post(headers)
    |> Autogenesis.AI.Cost.track_usage()
  end

  @doc """
  IS PROMPT CACHING ON (LLM-CALLS-PLAN A, owner Sep 25 2026)? On by default and
  off in dev: a cached prefix is only worth its 25% write premium when a later
  call reads it, and dev has too little traffic for that – every write there
  was money spent for nothing. ONE switch, read by every place that marks a
  prompt for the cache: `build_system_blocks/1` below (the builder, the
  single calls through `AI.tool_call/4`, Ask Mimi's system prompt) and
  `AskMimi.cache_tail/1` (its conversation).
  """
  def cache_on?, do: Application.get_env(:autogenesis, :prompt_cache, true) != false

  # Accepts a plain string (treated as ONE cached block) or a list of blocks:
  #   [%{text: "...", cache: true}, %{text: "...", cache: false}]
  # Cached blocks get a cache_control breakpoint. Anthropic caches the prefix UP
  # TO AND INCLUDING each marked block, so we mark the last static block.
  # With caching off (`cache_on?/0`) the same blocks go without a mark.
  def build_system_blocks(system) when is_binary(system) do
    [cache_mark(%{"type" => "text", "text" => system}, true)]
  end

  def build_system_blocks(blocks) when is_list(blocks) do
    Enum.map(blocks, fn
      %{text: text} = b -> cache_mark(%{"type" => "text", "text" => text}, Map.get(b, :cache) == true)
    end)
  end

  @doc "A content block with the cache mark on it – when asked for and caching is on."
  def cache_mark(block, true), do: if(cache_on?(), do: Map.put(block, "cache_control", %{"type" => "ephemeral"}), else: block)
  def cache_mark(block, _), do: block

  # ====================================================================
  # CEREBRAS ADAPTER (OpenAI chat-completions shape)
  # ====================================================================
  # The tool loop, extract_json_ast, and track_usage all speak the Anthropic
  # body shape. This adapter translates OUTBOUND (system blocks / content
  # blocks / tools → OpenAI messages + functions) and INBOUND (choices /
  # tool_calls / usage → Anthropic-shaped content blocks + stop_reason), so
  # NOTHING upstream changes. A mixed conversation also works: a turn
  # answered by Claude (fallback) converts cleanly on the next Cerebras call.

  def call_cerebras_raw(system_blocks, messages, temperature, opts) do
    openai_messages =
      [%{"role" => "system", "content" => system_text(system_blocks)}] ++
        (messages |> Enum.map(&to_openai_message/1) |> List.flatten())

    # :nothink is the GLM empty-turn retry (see below): the GLM chat template's
    # own reasoning switch is a "/nothink" suffix on the LAST USER TURN, so it
    # is applied to the rendered messages, not the sampler params. Appending to
    # the last user message (not inserting a new turn) keeps the conversation
    # shape identical, so the provider's prefix cache still covers everything
    # up to the final turn — the retry costs one turn of cache miss, not the
    # whole prompt.
    openai_messages =
      if Keyword.get(opts, :nothink, false),
        do: append_nothink(openai_messages),
        else: openai_messages

    # Image-bearing conversations go to the vision model; text-only routes by
    # TASK (generate → build model, evolve/fix → evolve model — see PER-TASK
    # MODEL ROUTING above). Detected AFTER conversion, so it keys off what
    # will actually be sent (image_url parts) rather than attachment
    # bookkeeping. gen_routed_model records the lane for cost attribution.
    model =
      if Enum.any?(openai_messages, &openai_message_has_image?/1) do
        Process.put(:gen_used_vision_model, true)
        cerebras_vision_model()
      else
        # No default here on purpose: a call with no gen_mode set (e.g. a
        # smoke_refine fix_code from draft-publish, which never ran
        # build_app/evolve_code) must fall to cerebras_model_for's catch-all
        # (the gpt-oss chain), NOT be mistaken for a fresh build.
        # :model_override is run_single_shot's LAST-ATTEMPT family switch on
        # repeated :bad_envelope (the empty-turn retry no longer uses it —
        # every empty-turn recovery is now in-family: knob, /nothink, or an
        # as-is gemma retry; see below). Note the image branch above wins
        # BEFORE this is consulted, so an override can never move a
        # vision conversation off the vision model.
        # current_lane/0, not :gen_mode — a fix_code inside a fresh build must
        # land on the EDIT model (gpt-oss), not on the build model.
        Keyword.get(opts, :model_override) || cerebras_model_for(current_lane())
      end

    Process.put(:gen_routed_model, model)

    # ...and separately remember the model that ran the GENERATE lane. Attributing
    # a build to :gen_routed_model records whichever model spoke LAST, and the
    # last speaker is almost always a fix_code pass on the edit model — so a
    # fresh build generated by zai-glm was filed under gpt-oss-120b.
    #
    # This was harmless while :generate ran on Claude (generation_model_name/0's
    # first branch caught it before ever reading the routed model) and became
    # wrong the moment BOTH lanes moved to Cerebras — i.e. exactly when which
    # build model produced an app started to be the interesting question.
    if current_lane() == :generate and Process.get(:gen_build_model) == nil do
      Process.put(:gen_build_model, model)
    end

    payload = %{
      "model" => model,
      "max_completion_tokens" => cerebras_max_completion(),
      "temperature" => temperature,
      "messages" => openai_messages
    }

    # reasoning_effort is now per model FAMILY (see reasoning_effort_for/1):
    # gpt-oss from :cerebras_reasoning_effort, the GLM build lane at "medium",
    # the vision lane never. A family observed rejecting the parameter is
    # remembered and skipped from then on, so this can never wedge the lane.
    # :reasoning_override is the empty-turn retry lowering effort (see below) —
    # it is the ONLY thing that makes that retry different from the call that
    # just failed, so it wins over the configured effort.
    sent_effort =
      if reasoning_unsupported?(model) do
        nil
      else
        case Keyword.get(opts, :reasoning_override) || reasoning_effort_for(model) do
          effort when is_binary(effort) -> effort
          _ -> nil
        end
      end

    payload =
      if sent_effort, do: Map.put(payload, "reasoning_effort", sent_effort), else: payload

    # GLM EMPTY-TURN RETRY, STRUCTURED HALF. The /nothink template suffix alone
    # was observed NOT to disable thinking on zai-glm-4.7 — the retry it was
    # supposed to fix logged reasoning_chars=112547 AFTER the switch, i.e. the
    # serving stack never rendered the no-thinking template variant, and the
    # "different retry" was the same request twice (the exact failure the
    # empty-turn ladder exists to prevent). So the retry now sends BOTH forms:
    # the template suffix (works where the raw chat template is rendered) and
    # the OpenAI-compat structured switch vLLM/SGLang-style stacks honor
    # (chat_template_kwargs.enable_thinking=false). Whichever the stack
    # understands wins; a stack honoring neither still lands on the
    # second-empty-turn guard. A 400 while this param is in flight is learned
    # once per family and stripped, same pattern as reasoning_effort.
    payload =
      if Keyword.get(opts, :nothink, false) and not template_kwargs_unsupported?(model) do
        Map.put(payload, "chat_template_kwargs", %{"enable_thinking" => false})
      else
        payload
      end

    payload =
      if Keyword.get(opts, :tools, true) do
        Map.put(payload, "tools", Enum.map(Autogenesis.AI.generation_tools(), &to_openai_tool/1))
      else
        payload
      end

    payload =
      case Keyword.get(opts, :tool_choice) do
        %{"type" => "none"} -> Map.put(payload, "tool_choice", "none")
        _ -> payload
      end

    case model_post(@cerebras_endpoint,
           headers: [{"authorization", "Bearer " <> cerebras_api_key()}],
           json: payload,
           receive_timeout: @timeout,
           retry: :transient,
           max_retries: 5
         ) do
      {:ok, %{status: 200, body: body}} ->
        adapted = from_openai_body(body)

        if empty_model_turn?(adapted) do
          # A 200 whose message has NO text and NO tool_calls. The GLM/reasoning
          # failure mode: the model burned max_completion_tokens on reasoning
          # (finish_reason "length", content null, everything in
          # reasoning_content) — most common on the largest prompts (profile
          # evolves). Untrapped, this flowed downstream as a "successful" empty
          # end_turn and died as :bad_envelope with a BLANK snippet.
          #
          # NO Claude fallback here, by policy (see BUILD ENGINE SWITCH above):
          # retry ONCE on Cerebras, then fail loudly with the diagnostics.
          #
          # THE RETRY MUST BE DIFFERENT OR IT IS FREE MONEY BURNED. This failure
          # is a reasoning-budget blowout, not a flaky socket: the model spent
          # every one of max_completion_tokens thinking and emitted no content.
          # An IDENTICAL second request reproduces it — observed live at 142k
          # reasoning chars, then 163k on the retry, 40 000 completion tokens
          # each, for zero output. So the retry only happens when we can
          # actually change the request, which today means lowering
          # reasoning_effort on the one model family that accepts it. On glm /
          # gemma there is no knob, so we fail immediately rather than pay twice
          # for the same answer.
          retried? = Keyword.get(opts, :empty_retry_done, false)
          # "Tunable" has to mean "lowering the knob CHANGES THE OUTCOME", not
          # "the provider accepts the parameter". GLM accepts it and does not
          # obey it — measured on build 392, both turns in the same generation:
          #
          #   empty turn, reasoning_chars=162826, completion_tokens=40000
          #     -> retrying once at reasoning_effort=low
          #   empty turn, reasoning_chars=165208, completion_tokens=40000
          #     -> second empty turn, giving up
          #
          # Reasoning went UP on the low-effort retry. By this function's own
          # rule ("the retry MUST be different or it is free money burned") the
          # effort-knob retry was never a retry on GLM — it was the same
          # request twice, and it cost the user the whole build.
          #
          # But "the effort KNOB is inert" is not "GLM has no reasoning
          # levels". The GLM chat template defines its own switch — a user
          # turn ending in "/nothink" renders the no-thinking variant of the
          # template, and the model emits content directly instead of
          # reasoning first. That IS a different reasoning level (the lowest
          # one), it is request-level so it survives any provider that
          # ignores sampler params, and it attacks the failure at its cause:
          # an empty turn here is BY DEFINITION a reasoning-budget blowout
          # (all 40k completion tokens spent thinking, zero content), so the
          # one retry that provably changes the outcome is the one where the
          # model cannot think at all — the entire budget goes to the
          # document. The first attempt already banked medium-effort
          # reasoning quality; the retry trades thinking for actually
          # shipping, which beats losing the build outright.
          #
          # So the ladder is: obeys-the-knob families lower the knob;
          # GLM retries IN-FAMILY with thinking disabled (keeping the build
          # lane's model on the build lane's task — see BUILD ENGINE SWITCH:
          # the whole point of the split is that fresh builds get the build
          # model); a family with NO reasoning control at all (gemma) just
          # retries as-is. NO cross-family escalation for gemma: it is the
          # VISION lane, and the text models cannot read the images — and
          # the model routing above picks the vision model whenever the
          # messages carry image parts, BEFORE consulting :model_override,
          # so a cross-family override was a no-op that merely made the log
          # lie about which model ran. An identical gemma retry is a real
          # coin-flip rather than a guaranteed reproduction only because
          # gemma's failure here isn't a reasoning blowout (it has no
          # reasoning) — it's an ordinary length overrun, which a second
          # sample can land under.
          tunable? = reasoning_effort_for(model) != nil and not effort_inert?(model)
          glm? = glm_model?(model)

          outcome =
            cond do
              retried? ->
                "second empty turn, giving up."

              tunable? ->
                "retrying once at reasoning_effort=low."

              glm? ->
                "reasoning_effort is inert on #{model} — retrying once in-family " <>
                  "with thinking disabled (/nothink + chat_template_kwargs)."

              true ->
                "no reasoning control on #{model} — retrying once as-is " <>
                  "(vision lane: a different family can't read the images)."
            end

          Logger.warning(
            "Cerebras returned an EMPTY turn (finish_reason=#{inspect(openai_finish_reason(body))}, " <>
              "reasoning_chars=#{openai_reasoning_size(body)}, " <>
              "completion_tokens=#{get_in(body, ["usage", "completion_tokens"]) || 0}, " <>
              "model=#{model}) — " <> outcome
          )

          if retried? do
            {:error, :empty_completion}
          else
            # :reasoning_override only where the family takes the parameter —
            # sending it to gemma would 400 (learned-then-retried, but that's
            # a wasted round-trip on a path that's already a second attempt).
            retry_opts =
              opts
              |> Keyword.put(:empty_retry_done, true)
              |> then(fn o ->
                cond do
                  tunable? ->
                    Keyword.put(o, :reasoning_override, "low")

                  glm? ->
                    o
                    |> Keyword.put(:reasoning_override, "low")
                    |> Keyword.put(:nothink, true)

                  true ->
                    o
                end
              end)

            call_cerebras_raw(system_blocks, messages, temperature, retry_opts)
          end
        else
          {:ok, %{status: 200, body: adapted}}
          |> Autogenesis.AI.Cost.track_usage()
        end

      # A 400 while an OPTIONAL parameter is in flight means this family may
      # not take it after all. Learn it once, drop the parameter, and retry —
      # so a provider that rejects it costs one round-trip at boot instead of
      # breaking every build. Each learn-and-retry is guarded by its own
      # persistent_term flag, so neither branch can loop.
      {:ok, %{status: 400, body: body}} ->
        cond do
          # chat_template_kwargs was sent (nothink retry) and bounced: mark the
          # family, resend with the /nothink suffix only. Checked FIRST and
          # without inspecting the body — the param is only ever sent on an
          # already-failing retry path, so any 400 here is worth one attempt
          # without it.
          Keyword.get(opts, :nothink, false) and not template_kwargs_unsupported?(model) ->
            mark_template_kwargs_unsupported(model)

            Logger.warning(
              "Cerebras returned 400 with chat_template_kwargs on #{model} — " <>
                "marking the family unsupported and retrying with /nothink only."
            )

            call_cerebras_raw(system_blocks, messages, temperature, opts)

          not is_nil(sent_effort) and reasoning_param_rejected?(body) ->
            mark_reasoning_unsupported(model)

            Logger.warning(
              "Cerebras rejected reasoning_effort=#{sent_effort} on #{model} — " <>
                "marking the family unsupported and retrying without it."
            )

            call_cerebras_raw(
              system_blocks,
              messages,
              temperature,
              Keyword.delete(opts, :reasoning_override)
            )

          true ->
            Logger.error("Cerebras returned 400: #{inspect(body) |> String.slice(0, 400)}")
            {:error, {:cerebras_http, 400}}
        end

      {:ok, %{status: status, body: body}} ->
        Logger.error("Cerebras returned #{status}: #{inspect(body) |> String.slice(0, 400)}")

        {:error, {:cerebras_http, status}}

      {:error, reason} ->
        Logger.error("Cerebras request failed: #{inspect(reason)}")

        {:error, {:cerebras_transport, reason}}
    end
  end

  # Appends the GLM chat template's thinking-off switch to the final user turn.
  # Content is either a plain string or a list of typed parts (the GLM lane is
  # text-only — image-bearing calls route to the vision model before :nothink
  # can ever be set — but the parts shape is handled anyway so a lane change
  # can't silently corrupt a message). A conversation with no user turn at all
  # is returned unchanged: there is nothing to switch, the retry then
  # legitimately reproduces, and the second-empty-turn guard above gives up.
  defp append_nothink(messages) do
    case messages
         |> Enum.with_index()
         |> Enum.reverse()
         |> Enum.find(fn {m, _i} -> m["role"] == "user" end) do
      nil -> messages
      {msg, i} -> List.replace_at(messages, i, nothink_message(msg))
    end
  end

  defp nothink_message(%{"content" => content} = msg) when is_binary(content),
    do: Map.put(msg, "content", content <> "\n/nothink")

  defp nothink_message(%{"content" => parts} = msg) when is_list(parts),
    do: Map.put(msg, "content", parts ++ [%{"type" => "text", "text" => "/nothink"}])

  defp nothink_message(msg), do: msg

  # NOTE: there is deliberately NO per-call Claude fallback (see BUILD ENGINE
  # SWITCH above — Claude is an explicit backend option only, never in the
  # build/evolve loop). An empty Cerebras turn retries once, then errors.
  # Anthropic system blocks → one system string. Cerebras has no per-block
  # prompt-cache markers; the cache flags are simply dropped (their pricing
  # and ingest speed make resending the catalog acceptable).
  defp system_text(system) when is_binary(system), do: system

  defp system_text(blocks) when is_list(blocks) do
    Enum.map_join(blocks, "\n\n", fn
      %{text: text} -> text
      %{"text" => text} -> text
      other -> to_string(other)
    end)
  end

  # ---- Anthropic-shaped message → OpenAI message(s) ----
  # tool_result user turns fan out to one role:"tool" message per result.
  defp to_openai_message(%{"role" => "user", "content" => content}) when is_list(content) do
    case Enum.filter(content, &(is_map(&1) and &1["type"] == "tool_result")) do
      [] ->
        %{"role" => "user", "content" => to_openai_content(content)}

      results ->
        Enum.map(results, fn r ->
          %{
            "role" => "tool",
            "tool_call_id" => r["tool_use_id"] || "call_0",
            "content" => to_string(r["content"] || "")
          }
        end)
    end
  end

  defp to_openai_message(%{"role" => "assistant", "content" => content}) when is_list(content) do
    text =
      content
      |> Enum.filter(&(is_map(&1) and &1["type"] == "text"))
      |> Enum.map_join("\n", & &1["text"])

    calls =
      content
      |> Enum.filter(&(is_map(&1) and &1["type"] == "tool_use"))
      |> Enum.map(fn t ->
        %{
          "id" => t["id"] || "call_0",
          "type" => "function",
          "function" => %{
            "name" => t["name"],
            "arguments" => Jason.encode!(t["input"] || %{})
          }
        }
      end)

    base = %{"role" => "assistant", "content" => if(text == "", do: nil, else: text)}
    if calls == [], do: base, else: Map.put(base, "tool_calls", calls)
  end

  defp to_openai_message(%{"role" => role, "content" => content}) when is_binary(content),
    do: %{"role" => role, "content" => content}

  defp to_openai_message(other), do: other

  defp to_openai_content(content) when is_list(content) do
    blocks = Enum.flat_map(content, &to_openai_content_block/1)

    case blocks do
      [] -> ""
      [single] -> [single]
      blocks -> blocks
    end
  end

  defp to_openai_content_block(%{"type" => "text", "text" => text}) when is_binary(text) do
    [%{"type" => "text", "text" => text}]
  end

  defp to_openai_content_block(%{
         "type" => "image",
         "source" => %{"type" => "base64", "media_type" => media_type, "data" => data}
       })
       when is_binary(media_type) and is_binary(data) do
    [
      %{
        "type" => "image_url",
        "image_url" => %{"url" => "data:#{media_type};base64,#{data}"}
      }
    ]
  end

  # PDF document blocks have no OpenAI-compat equivalent and neither Cerebras
  # model reads them — the block is dropped, and the model works from the
  # hosted-URL + doctrine TEXT that build_user_content added alongside it
  # (enough to embed a PdfViewer, not enough to read the contents). Logged so
  # a "the app ignored my PDF's contents" report is diagnosable.
  defp to_openai_content_block(%{"type" => "document"}) do
    Logger.warning(
      "Dropping PDF document block for Cerebras (no OpenAI-compat document support) — " <>
        "the model sees the file's hosted URL but not its contents."
    )

    []
  end

  defp to_openai_content_block(_), do: []

  defp openai_message_has_image?(%{"content" => parts}) when is_list(parts) do
    Enum.any?(parts, &(is_map(&1) and &1["type"] == "image_url"))
  end

  defp openai_message_has_image?(_), do: false

  defp to_openai_tool(%{"name" => name, "description" => desc, "input_schema" => schema}) do
    %{
      "type" => "function",
      "function" => %{"name" => name, "description" => desc, "parameters" => schema}
    }
  end

  # ---- OpenAI response body → Anthropic-shaped body ----
  defp from_openai_body(body) do
    msg =
      body
      |> Map.get("choices", [])
      |> List.first()
      |> Kernel.||(%{})
      |> Map.get("message", %{})

    tool_blocks =
      (msg["tool_calls"] || [])
      |> Enum.map(fn tc ->
        f = tc["function"] || %{}

        input =
          case Jason.decode(f["arguments"] || "{}") do
            {:ok, m} when is_map(m) -> m
            _ -> %{}
          end

        %{
          "type" => "tool_use",
          "id" => tc["id"] || "call_0",
          "name" => f["name"],
          "input" => input
        }
      end)

    # Content may be a plain string OR a list of typed parts (some
    # OpenAI-compatible servers return [{"type":"text","text":...}]). A model's
    # "reasoning_content" is deliberately NOT promoted to text — thoughts are
    # not the answer; an empty content is handled by the caller's fallback.
    content_text =
      case msg["content"] do
        t when is_binary(t) ->
          t

        parts when is_list(parts) ->
          parts
          |> Enum.filter(&(is_map(&1) and is_binary(&1["text"])))
          |> Enum.map_join("\n", & &1["text"])

        _ ->
          ""
      end

    text_blocks =
      if content_text != "", do: [%{"type" => "text", "text" => content_text}], else: []

    # Preserve truncation instead of discarding finish_reason: "length" maps to
    # Anthropic's "max_tokens", so downstream can tell a clean end_turn from an
    # output that hit the cap (a truncated AST envelope is diagnosable, not a
    # mystery :bad_envelope).
    finish = openai_finish_reason(body)

    stop_reason =
      cond do
        tool_blocks != [] -> "tool_use"
        finish == "length" -> "max_tokens"
        true -> "end_turn"
      end

    if finish == "length" and content_text != "" do
      Logger.warning(
        "Cerebras output hit max_completion_tokens (#{String.length(content_text)} chars of " <>
          "partial text) — the emitted AST is likely truncated."
      )
    end

    u = Map.get(body, "usage") || %{}

    # Cerebras prefix-cache accounting (OpenAI-compat shape:
    # usage.prompt_tokens_details.cached_tokens; alternate key handled
    # defensively). Mapped into the Anthropic-shaped keys track_usage already
    # accumulates, with input_tokens = the NON-cached remainder so the cost
    # math matches the provider's own dashboard columns. Cache "writes" are a
    # subset of billed input, so they're recorded for observability only.
    details = u["prompt_tokens_details"] || %{}
    cached_read = details["cached_tokens"] || u["cache_read_input_tokens"] || 0
    cache_write = details["cache_write_tokens"] || u["cache_creation_input_tokens"] || 0
    prompt_tokens = u["prompt_tokens"] || 0

    %{
      "content" => text_blocks ++ tool_blocks,
      "stop_reason" => stop_reason,
      "usage" => %{
        "input_tokens" => max(prompt_tokens - cached_read, 0),
        "output_tokens" => u["completion_tokens"] || 0,
        "cache_read_input_tokens" => cached_read,
        "cache_creation_input_tokens" => cache_write
      }
    }
  end

  defp openai_finish_reason(body) do
    body
    |> Map.get("choices", [])
    |> List.first()
    |> Kernel.||(%{})
    |> Map.get("finish_reason")
  end

  # Chars of reasoning the model emitted (GLM/Qwen "reasoning_content", some
  # servers "reasoning") — diagnostic only, so the empty-turn log can show
  # whether the budget went to thinking.
  defp openai_reasoning_size(body) do
    msg =
      body
      |> Map.get("choices", [])
      |> List.first()
      |> Kernel.||(%{})
      |> Map.get("message", %{})

    case msg["reasoning_content"] || msg["reasoning"] do
      t when is_binary(t) -> String.length(t)
      _ -> 0
    end
  end

  # No text AND no tool call — nothing downstream can act on.
  defp empty_model_turn?(%{"content" => content}) when is_list(content) do
    not Enum.any?(content, fn b ->
      is_map(b) and b["type"] in ["text", "tool_use"]
    end)
  end

  defp empty_model_turn?(_), do: true

  def claude_api_key do
    Application.get_env(:autogenesis, :anthropic_api_key) || System.get_env("ANTHROPIC_API_KEY") ||
      raise "Missing Anthropic API key: set :autogenesis, :anthropic_api_key or ANTHROPIC_API_KEY"
  end

  @doc "The one model every Anthropic call in the platform uses (see @platform_model)."
  def platform_model do
    Application.get_env(:autogenesis, :platform_model, @platform_model)
  end

  @doc "The builder's model – the platform model, like every other call."
  def claude_model, do: platform_model()

  # $ per 1M tokens at the platform model's standard rates – the one price list
  # every helper call is recorded at (Cost, NotificationRequest, Screening).
  # Override: config :autogenesis, :platform_pricing, %{input: _, output: _, …}
  @platform_pricing %{input: 3.0, output: 15.0, cache_write: 3.75, cache_read: 0.30}

  def platform_pricing do
    case Application.get_env(:autogenesis, :platform_pricing) do
      %{} = override -> Map.merge(@platform_pricing, override)
      _ -> @platform_pricing
    end
  end
end
