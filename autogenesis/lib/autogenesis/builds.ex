defmodule Autogenesis.Builds do
  @moduledoc """
  Business logic for the build lifecycle: creation, evolution, deletion,
  selection, versioning, and state loading.
  """

  require Logger
  alias Autogenesis.{Sandbox, AI, ActionExecutor}

  @location_dependent_topics ~w(weather air_quality)

  # ====================================================================
  # READS
  # ====================================================================

  def list_for_user(user_id), do: Sandbox.list_builds(user_id)
  def get!(id), do: Sandbox.get_build!(id)

  # ====================================================================
  # STATE LOADING
  # ====================================================================

  def load_state(build, user_id, user_context \\ %{}, opts \\ []) do
    # AUDIENCE SURFACE (Phase 2): resolve the tree this viewer's tier sees
    # BEFORE anything else — on_mount, live-topic subscription, and the join
    # payload all speak the viewer's surface. Linked surfaces resolve to the
    # internal (base) tree; "internal" (the default) is Phase-1 behavior
    # exactly, so existing callers are untouched.
    tier = Keyword.get(opts, :tier, "internal")
    owner_socials = Keyword.get(opts, :owner_socials, %{})

    # Localize per JOIN from the client's live coordinates: follow_device weather
    # tracks the user's current location (and self-heals when location was off at
    # creation). No-op without coords, so baked coords still serve. Done BEFORE
    # on_mount so the first weather fetch uses the live location, and the returned
    # ast (used for live-topic subscription) targets the right TopicServer.
    doc = decode_ast(build.raw_code)

    ast = Autogenesis.Audiences.resolve(doc, tier)

    ast = localize_for_session(ast, user_context)

    # PER-SURFACE STATE (Phase 2): mount + return exactly ONE surface. Each
    # surface persists to its OWN app_state row. The namespace is explicit (a
    # surface switch names it via :surface), else the viewer's tier namespace
    # (linked → internal).
    surface =
      Keyword.get(opts, :surface) || Autogenesis.Audiences.state_namespace(doc, tier)

    # The tree backing that namespace (from the localized ast, so its on_mount +
    # weather use live coords): the fork for private/external, the base otherwise.
    tree = Autogenesis.Audiences.tree_for_namespace(ast, surface)

    versions = Sandbox.list_app_versions_for_build(build.id)
    latest_index = max(0, length(versions) - 1)

    # Relative-date macros in the baked seed ("$today+3d", "$now-2h") expand NOW.
    # The $event_date family anchors on the OCCASION rather than on today, so
    # a run of show reads "doors at 7:30 on the day" instead of 7:30 on
    # whatever day the page first happened to be opened. Occurrence.next/2 is
    # the platform's one answer to when this happens; nil (ongoing, tbd) makes
    # $event_date behave exactly like $today.
    seed_anchor = Autogenesis.Occurrence.next(build)
    # BOTH HALVES of the seed: `seed_raw` is the declaration as written, which
    # is what SeedMerge compares to tell a changed declaration from an
    # unchanged one, and `seed_state` is what would actually be written.
    seed_raw = Map.get(tree, "state", %{})
    seed_state = Autogenesis.SeedDates.expand(seed_raw, seed_anchor)
    schemas_raw = Map.get(tree, "schemas") || %{}
    # Which nodes read which state key — the second fingerprint DataContract
    # uses to recognise a rename. Computed once per mount, off the same tree
    # the seed came from.
    tree_bindings = Autogenesis.DataContract.bindings(tree)

    # on_mount + persist run inside the per-build writer, on THIS surface's row:
    # simultaneous joins (or a join racing a dispatch) serialize instead of
    # clobbering each other. $local writes from on_mount are split out as
    # per-client defaults; the mounted state persists so the first tap doesn't
    # revert live data to baked samples.
    {mounted_state, initial_local, effects} =
      case Autogenesis.Builds.StateServer.update_on(build.id, surface, fn stored ->
             # DATA-PLAN §1: a THREE-way merge, not two. `Map.merge(seed_state,
             # stored)` seeded a key an evolve had just ADDED and let the live
             # value win everywhere else — which is right for what the event
             # has lived, and meant a changed seed could NEVER land again,
             # because this mount persists what it merged. The first mount
             # froze every seeded value for the life of the event.
             #
             # With the baseline this mount recorded last time, each key is
             # decided by asking whether the DECLARATION changed: unchanged
             # keeps the live value (byte-for-byte the old behaviour, and the
             # path every accumulating list takes), changed and untouched
             # adopts the new declaration, changed and diverged merges row by
             # row. No baseline recorded yet — every event alive today, on its
             # next mount — falls through to the live value exactly as before.
             recorded = Autogenesis.SeedBaseline.read(build.id, surface)

             next_baseline =
               seed_raw
               |> Autogenesis.SeedMerge.baseline(seed_state)
               |> Map.put("schemas", schemas_raw)
               |> Map.put("bindings", tree_bindings)

             # DATA-PLAN §2, and it runs BEFORE the merge so a carried key is
             # merged under the name the page now binds. A rename was the one
             # way an evolve could still lose an event's data: the rows sit
             # under the old name while the page reads the new one, and every
             # guest opens an empty event. Nothing else in the pipeline could
             # see it — ValidatorSuite.run/1 takes one tree — and the contract
             # was a sentence in the prompt asking the model not to.
             {stored, carried} =
               Autogenesis.DataContract.migrate_state(
                 Autogenesis.SeedBaseline.state_raw(recorded),
                 seed_raw,
                 stored,
                 {Autogenesis.SeedBaseline.bindings(recorded), tree_bindings}
               )

             # The heavier half, and a DB touch, so only when the declaration
             # of the collections actually moved.
             recorded_schemas = Autogenesis.SeedBaseline.schemas(recorded)

             if recorded && recorded_schemas != schemas_raw do
               Autogenesis.DataContract.migrate_collections(
                 build.id,
                 recorded_schemas,
                 schemas_raw,
                 surface
               )
             end

             if carried != [] do
               Logger.info(
                 "DataContract: build #{build.id}/#{surface} carried state " <>
                   inspect(carried)
               )
             end

             base =
               if map_size(stored) > 0 do
                 Autogenesis.SeedMerge.merge(recorded, seed_raw, seed_state, stored)
               else
                 seed_state
               end

             # Inside the writer, so the baseline can never describe a seed
             # other than the one this mount just applied.
             Autogenesis.SeedBaseline.record(build.id, surface, recorded, next_baseline)

             # Declarative $local defaults from this surface's "local" map,
             # seeded BEFORE on_mount so on_mount can override.
             base =
               seed_local_defaults(
                base,
                Autogenesis.SeedDates.expand(Map.get(tree, "local"), seed_anchor)
              )

             # STATS-PLAN §2.1: the host's finish line, into the key the page
             # declares in "goal_target". Here rather than in a mirror of its
             # own, for the same reason the date macros expand here — this is
             # where the page's state is established, so the target is right on
             # the first paint and the platform's number wins over whatever the
             # builder seeded as a placeholder. Before on_mount, so on_mount can
             # still read it.
             base = Autogenesis.Outcome.apply_goal_target(base, tree, build)

             {mounted, effects} =
               run_on_mount(tree, base, user_id, build, owner_socials, user_context, surface, opts[:preview])

             {mounted, initial_local} = ActionExecutor.split_local_writes(mounted)
             Autogenesis.LlmResult.stage(build.id, surface, mounted, effects,
               fn saved, signals -> {saved, initial_local, signals} end, 0)
           end) do
        {:ok, result} ->
          result

        {:error, reason} ->
          # Degrade to a read-only view rather than failing the join.
          Logger.error(
            "load_state: serialized mount failed for build #{build.id}/#{surface}: #{inspect(reason)}"
          )

          # get_raw keeps string keys — get would atomize them and this merge
          # would then produce duplicate string/atom keys for the same field.
          key = if surface == "internal", do: "app_state", else: "app_state:#{surface}"
          stored = Sandbox.Store.get_raw(build.id, key, nil) || %{}

          base =
            Autogenesis.SeedMerge.merge(
              Autogenesis.SeedBaseline.read(build.id, surface),
              seed_raw,
              seed_state,
              stored
            )
          {base, %{}, []}
      end

    %{
      build: build,
      ast: ast,
      surface: surface,
      state: mounted_state,
      initial_local: initial_local,
      versions: versions,
      latest_index: latest_index,
      effects: effects
    }
  end

  # Merge the AST's declarative "local" map into state as $local.<key> entries
  # (the flat form split_local_writes/1 later peels into initial_local). Seeded
  # BEFORE on_mount so on_mount can override; a no-op when "local" is absent.
  defp seed_local_defaults(state, local) when is_map(local) do
    Enum.reduce(local, state, fn {k, v}, acc ->
      Map.put(acc, "$local.#{k}", v)
    end)
  end

  defp seed_local_defaults(state, _), do: state

  defp run_on_mount(
         ast,
         base_state,
         user_id,
         build,
         owner_socials,
         user_context,
         surface,
         preview
       ) do
    build_id = Map.get(build, :id)
    on_mount = Map.get(ast, "on_mount", [])
    caller = mount_caller_context(user_id, build_id, user_context)

    # Context passed to the executor on EVERY on_mount action. The executor
    # (execute/3) injects this under "$context" itself, so we must pass it as
    # the 3rd arg rather than baking it into state — otherwise the executor
    # overwrites $context with its empty default and subscribe_notification
    # sees no caller_id/build_id ("missing $context"). Note: the key is
    # "caller_id" to match what ActionExecutor reads, NOT "user_id".
    # `caller` already carries caller_name/avatar/language, the caller_<field>
    # social stamps, AND (Phase 2) the caller locale/timezone/derived display
    # facets — merge the whole map so on_mount sees the same $context a dispatch
    # would; the explicit keys below override where they must.
    context =
      Map.merge(caller, %{
        "caller_id" => user_id,
        "is_member" => app_member?(build_id, user_id),
        "build_id" => build_id,
        # PER-SURFACE STATE (Phase 2): the surface being mounted, so a fork's
        # on_mount collection loaders read that fork's rows, not the shared pool.
        "surface" => surface,
        "ast" => ast,
        # PROFILE PRIMITIVES (Phase 3): on_mount is promised the same identity
        # fields as a dispatch — owner-fill source + caller_<field> stamps.
        "owner_socials" => owner_socials,
        # on_mount establishes the INITIAL state (seeding, first load). Triggers
        # must not fire here — loading already-"done" records isn't a transition.
        "suppress_triggers" => true,
        # Initial page load runs on EVERY client join, so notify* actions must
        # no-op here (a notify at load would nag on every visit).
        "on_mount" => true,
        "page_preview" => !!preview,
        # THE EVENT'S OWN FACTS, gated for this viewer. on_mount is where a
        # page's fetches run — the weather at the venue, the map, the drive
        # time — and every one of them read `$context.event.*` as nil until
        # now, because the projection existed only on the client. See
        # Autogenesis.EventContext for why the gate travels with it.
        "event" => Autogenesis.EventContext.for_build(build, user_id),
        # LIVE-DATA-PLAN §3: a past event's world reads keep what they settled
        # on instead of asking a vendor again on every open. UX-AUDIT-9 H2: a
        # called-off event stands down the same way, on the same predicate.
        "data_frozen" => Autogenesis.DataWindow.stood_down?(build)
      })

    # PERF: on_mount runs DURING join (its data is baked into the join reply, so
    # there's no second round-trip). The cost is that a multi-fetch app paid the
    # SUM of its provider latencies in series. So we run consecutive INDEPENDENT
    # fetch_data actions concurrently, while keeping everything else sequential
    # and in order — preserving any seeding / order dependencies. A fetch is only
    # treated as independent when its params are fully static (no $state/$local/
    # $action_payload refs), so a fetch that depends on a prior action never gets
    # reordered.
    actions = Enum.map(on_mount, fn id -> {id, get_in(ast, ["actions", id])} end)

    {final_state, effects} =
      actions
      |> chunk_mount_actions()
      |> Enum.reduce({base_state, []}, fn chunk, {acc_state, acc_effects} ->
        run_mount_chunk(chunk, acc_state, acc_effects, context)
      end)

    # Compute derived_keys once at load so derived-only UIs (lists/stats bound to
    # derived state) aren't blank before the first action. NOTE: this resolves
    # $state-based derivations only — derived keys that depend on $local (e.g. a
    # filter bound to $local.active_tag) must ALSO be recomputed client-side when
    # $local changes, since the server never sees $local.
    derived_state =
      final_state
      |> Map.put("$context", context)
      |> ActionExecutor.recompute_derived(ast)
      |> Map.delete("$context")
      # The mount just computed every `mine` key as THIS viewer, and this map
      # is what gets persisted for everyone. Take the per-viewer keys back out;
      # the join reply re-derives them at egress like any other read.
      |> Autogenesis.StateProjection.drop_viewer_derived(ast)

    {derived_state, effects}
  end

  # on_mount runs before the channel has assembled its reply context, but ASTs
  # are promised the same identity fields there as in an ordinary dispatch.
  defp mount_caller_context(user_id, _build_id, user_context) when is_integer(user_id) do
    user = Autogenesis.Accounts.get_user!(user_id)

    %{
      "caller_name" => Autogenesis.Accounts.User.signature_name(user),
      "caller_avatar" => user.profile_icon_emoji || user.profile_icon_url,
      # Viewer's platform content language ($context.caller_language) — lets
      # apps localize/greet in the reader's language. "en" default.
      "caller_language" => user.content_language || "en"
    }
    |> Map.merge(caller_social_stamps(Autogenesis.Accounts.User.socials(user)))
    |> Map.merge(caller_locale_stamps(user, user_context))
    |> Map.put("caller_pronouns", Autogenesis.Accounts.User.pronouns(user))
  rescue
    _ ->
      %{"caller_name" => "Member", "caller_avatar" => nil, "caller_language" => "en"}
      |> Map.merge(caller_social_stamps(%{}))
      |> Map.merge(caller_locale_stamps(nil, user_context))
      |> Map.put("caller_pronouns", "")
  end

  defp mount_caller_context(member_id, build_id, user_context) when is_binary(member_id) do
    case Autogenesis.Participants.get(build_id, member_id) do
      %{name: name} -> %{"caller_name" => name, "caller_avatar" => nil, "caller_language" => "en"}
      _ -> %{"caller_name" => "Guest", "caller_avatar" => nil, "caller_language" => "en"}
    end
    |> Map.merge(caller_social_stamps(%{}))
    |> Map.merge(caller_locale_stamps(nil, user_context))
    |> Map.put("caller_pronouns", "")
  end

  defp mount_caller_context(_user_id, _build_id, user_context),
    do:
      %{"caller_name" => "Guest", "caller_avatar" => nil, "caller_language" => "en"}
      |> Map.merge(caller_social_stamps(%{}))
      |> Map.merge(caller_locale_stamps(nil, user_context))
      |> Map.put("caller_pronouns", "")

  # PROFILE PRIMITIVES (Phase 3): one $context.caller_<field> per registry
  # entry, "" when unset — same contract as the channel's dispatch context.
  defp caller_social_stamps(socials) do
    Map.new(Autogenesis.Accounts.User.social_fields(), fn f ->
      {"caller_#{f}", Map.get(socials, f) || ""}
    end)
  end

  # CAPABILITY LAYER (Phase 2): the caller's locale/timezone + derived display
  # facets, as $context.caller_locale / caller_timezone / caller_currency / …
  # Locale is the stored PREFERENCE (device as fallback); timezone is the LIVE
  # device zone (current while travelling), else stored, else a country seed.
  # `user` is nil for guests (device-only). Mirrors the channel's dispatch path.
  defp caller_locale_stamps(user, user_context) do
    Autogenesis.Locale.display_facets(
      stored_locale: user && Autogenesis.Accounts.User.locale(user),
      stored_timezone: user && Autogenesis.Accounts.User.timezone(user),
      device_locale: device_locale(user_context),
      device_timezone: device_timezone(user_context)
    )
    |> Autogenesis.Locale.prefix_keys("caller_")
    # CALLER-LOCAL DATES: the client-reported UTC offset (minutes) rides the
    # same facet map, so ActionExecutor's date windows/streaks anchor "today"
    # on the joining viewer's wall clock at mount. 0 (UTC) when unreported.
    |> Map.put("caller_tz_offset", device_tz_offset(user_context))
  end

  # The client's live device locale/timezone from the join user_context (both
  # optional; a bad/blank tz is dropped so it can't poison the facet).
  defp device_locale(%{"locale" => l}) when is_binary(l) and l != "", do: l
  defp device_locale(_), do: nil

  defp device_timezone(%{"timezone" => tz}) when is_binary(tz) and tz != "" do
    if String.contains?(tz, "/"), do: tz, else: nil
  end

  defp device_timezone(_), do: nil

  # Client-reported UTC offset in minutes, clamped to real-world zones
  # (UTC-14..UTC+14). Unreported/garbage → 0, the pre-existing UTC behavior.
  defp device_tz_offset(%{"tz_offset" => n}) when is_integer(n) and n >= -840 and n <= 840,
    do: n

  defp device_tz_offset(_), do: 0

  # Account owners/collaborators and named invite participants are both real app
  # members. A bare public-link token is not. Keep this aligned with the channel's
  # role model so on_mount and interactive dispatch see the same identity.
  defp app_member?(build_id, member_id) when is_integer(member_id),
    do: Autogenesis.Sandbox.member?(build_id, member_id)

  defp app_member?(build_id, member_id) when is_binary(member_id),
    do: Autogenesis.Participants.exists?(build_id, member_id)

  defp app_member?(_build_id, _member_id), do: false

  # Group the on_mount list so consecutive independent fetches batch together
  # ({:par, [...]}), and everything else stays a single sequential step ({:seq}).
  defp chunk_mount_actions(actions) do
    actions
    |> Enum.chunk_by(fn {_id, a} -> parallelizable_fetch?(a) end)
    |> Enum.flat_map(fn
      [{_id, a} | _] = group ->
        if parallelizable_fetch?(a) and length(group) > 1 do
          [{:par, group}]
        else
          Enum.map(group, fn item -> {:seq, item} end)
        end

      [] ->
        []
    end)
  end

  defp run_mount_chunk({:seq, {id, action}}, state, effects, context) do
    case action do
      nil ->
        Logger.warning("on_mount references undefined action: #{id}")
        {state, effects}

      _ ->
        {s, e} = ActionExecutor.execute(action, state, context)
        {s, effects ++ e}
    end
  end

  defp run_mount_chunk({:par, group}, state, effects, context) do
    # Each independent fetch runs from the SAME base state and only writes its
    # own target, so merging is just collecting each target's value back in.
    group
    |> Task.async_stream(
      fn {_id, action} -> {action, ActionExecutor.execute(action, state, context)} end,
      timeout: 15_000,
      on_timeout: :kill_task,
      max_concurrency: 8
    )
    |> Enum.reduce({state, effects}, fn
      {:ok, {action, {s_i, e_i}}}, {acc_state, acc_eff} ->
        target = action["target"]

        acc_state =
          if is_binary(target),
            do: Map.put(acc_state, target, Map.get(s_i, target)),
            else: acc_state

        {acc_state, acc_eff ++ e_i}

      {:exit, reason}, {acc_state, acc_eff} ->
        Logger.warning("on_mount parallel fetch failed/timed out: #{inspect(reason)}")
        {acc_state, acc_eff}
    end)
  end

  # A fetch_data is safe to parallelize only when its params are fully static —
  # no $ references — so it can't depend on state written by an earlier action.
  defp parallelizable_fetch?(%{"type" => "fetch_data", "target" => t, "params" => params})
       when is_binary(t) do
    static_params?(params) and not history_fetch?(params)
  end

  defp parallelizable_fetch?(_), do: false

  defp static_params?(params) do
    case Jason.encode(params || %{}) do
      {:ok, json} -> not String.contains?(json, "$")
      _ -> false
    end
  end

  defp history_fetch?(params) when is_map(params), do: params["history"] in [true, "true"]
  defp history_fetch?(_), do: false

  defp decode_ast(nil), do: %{}
  defp decode_ast(""), do: %{}
  defp decode_ast("bad_code"), do: %{}

  defp decode_ast(raw_code) when is_binary(raw_code) do
    case Jason.decode(raw_code) do
      {:ok, ast} -> ast
      {:error, _} -> %{}
    end
  end

  # ====================================================================
  # GENERATION
  # ====================================================================

  @creation_job_key "creation_job"

  @doc """
  TRY AGAIN (PRODUCT-FLOW "A failed build is a dead end"). A build that failed
  after its model work – a crash, output that never became a page – goes back
  on the queue as it was first asked, on the SAME row, so the host's
  declarations stay where they were written. Declines are not failures and are
  not offered this: asking again gets the same answer.

  Returns `{:ok, build}` or `{:error, :not_found | :not_failed | :nothing_kept}`.
  The caller owns the ownership check and the quota.
  """
  def retry_generation(build_id, user_id) when is_integer(build_id) and is_integer(user_id) do
    with %Sandbox.Build{owner_id: ^user_id} = build <- Sandbox.get_build(build_id),
         {:failed, true} <- {:failed, build.raw_code == "bad_code"},
         %{"prompt" => _} = job <- Sandbox.Store.get_raw(build.id, @creation_job_key, nil) do
      {:ok, fresh} = Sandbox.update_build(build, %{raw_code: nil, title: "Building…", icon: "⏳"})

      job
      |> Map.put("user_id", user_id)
      |> Autogenesis.Workers.BuildRunner.new()
      |> Oban.insert()

      {:ok, fresh}
    else
      {:failed, false} -> {:error, :not_failed}
      nil -> {:error, :not_found}
      %Sandbox.Build{} -> {:error, :not_found}
      _ -> {:error, :nothing_kept}
    end
  end

  @doc "Can this failed build be tried again? (Failed, and not a decline.)"
  def retryable?(%Sandbox.Build{raw_code: "bad_code", id: id}) do
    match?(%{"prompt" => _}, Sandbox.Store.get_raw(id, @creation_job_key, nil))
  rescue
    _ -> false
  end

  def retryable?(_), do: false

  # What a host reads when a build fails for a reason that is ours. The raw
  # exception went to them before ("Build failed: …"); it goes to BuildFailure
  # and the log now, and they get a sentence and a Try again.
  @failed_words "Something went wrong making this event – try again."

  @doc """
  Creates a build and kicks off async LLM generation. Critically, the title
  and icon are determined SYNCHRONOUSLY before the build is created, so the
  reply to the client contains a fully-labeled build. Only the LLM call
  (which produces raw_code) happens in the background.
  """
  def create_from_prompt(prompt, user, user_context \\ %{}, attachments \\ [], opts \\ []) do
    # No synchronous router pass anymore — routing + title/icon are produced by
    # AI.build_app (Claude) in the background. The UI shows a "Building..."
    # placeholder during generation, so we create the build with a neutral
    # placeholder label and let the background task write the real title/icon
    # (AI.build_app updates them in the DB when the envelope comes back).
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: prompt,
        raw_code: nil,
        owner_id: user.id,
        title: "Building…",
        icon: "⏳"
      })

    user_id = user.id

    # EVENTS PIVOT (creation contract): prompt + time shape + audience shape.
    # Both are creation-time DECLARATIONS that live as platform data — never
    # inside the generated AST — so a later regeneration can't rewrite when
    # the event is or who it's for.
    #   * declared lifecycle → written to the build row NOW (the tile shows
    #     its time shape before generation finishes) and carried on the job
    #     so intake echoes it instead of guessing. Validated by
    #     lifecycle_changeset; a bad declaration is dropped, never fatal.
    #   * declared audience  → the visibility rung at birth: invite_only →
    #     private, public → public, link → the existing default (no write).
    declared_lifecycle = Keyword.get(opts, :declared_lifecycle)
    declared_lifecycle_param = Keyword.get(opts, :declared_lifecycle_param)
    declared_audience = Keyword.get(opts, :declared_audience)
    declared_place_vote = Keyword.get(opts, :declared_place_vote) == true

    # THE FOUR FACTS THAT PERSIST are written by one function, shared with the
    # gallery clone door. A second door that re-implements them is a second
    # place for a declaration to go missing, which is exactly how `setting`
    # was lost for weeks (see create_contract_test).
    apply_creation_declarations(build.id, user_id, opts)

    # SAVED LOOKS: the host's "Use on new events" look, declared BEFORE the
    # job is queued, so the page generation writes lands wearing it
    # (`DeclaredTheme.apply_generated/2` at persist_generated). A retry keeps
    # the same row and so the same declaration.
    Autogenesis.SavedLooks.wear_default(build.id, user_id, "prompt")
    # ASSISTANT-BLUEPRINT §3.7: and Mimi runs it the way this host usually does.
    Autogenesis.MimiDefaults.apply(build.id, user_id, "prompt")

    # The expensive LLM work runs on the bounded `:builds` Oban queue — NOT an
    # unsupervised Task — so we get backpressure (stay under Anthropic's limit),
    # automatic retry on transient crashes, and crash visibility. The user still
    # gets the "Building…" build back instantly here; the queue picks the job up
    # in well under a second under normal load (no perceptible latency change).
    job = %{
      "build_id" => build.id,
      "prompt" => prompt,
      "user_id" => user_id,
      "user_context" => user_context,
      "attachments" => attachments,
      "declared_lifecycle" => declared_lifecycle,
      "declared_lifecycle_param" => declared_lifecycle_param,
      "declared_audience" => declared_audience,
      # CREATE-PLAN §0: the host's OWN today, as their device reports it, so
      # intake resolves "tonight" and "the 4th" against the day the person is
      # actually having. Rides the job like the look does — it is read once by
      # the classifier and never stored — and a retry re-reads the same day,
      # which is the right answer even when the retry happens after midnight:
      # the sentence was written on that day.
      "today" => Keyword.get(opts, :today),
      # WALK 2026-10-09 F13: the zone the host is in, read once by the pass
      # that settles the channel, and only for an event that turns out online.
      "creator_zone" => Keyword.get(opts, :creator_zone),
      # Rides the job rather than the row: it only has to survive until the
      # pass that designs the page, and what that pass builds persists as the AST.
      "declared_place_vote" => declared_place_vote
    }

    # Kept beside the build so a failed one can be tried again exactly as it
    # was asked (`retry_generation/2`): the sentence, the attachments and every
    # declaration, with nothing for the host to type twice.
    Sandbox.Store.put_quiet(build.id, @creation_job_key, job)

    job
    |> Autogenesis.Workers.BuildRunner.new()
    |> Oban.insert()

    %{
      # Re-read so the reply already carries the declared lifecycle/visibility
      # the writes above stamped (the tile's first paint, not a later push).
      build: Sandbox.get_build!(build.id),
      builds: Sandbox.list_builds(user.id)
    }
  end

  @doc """
  The creation contract's DECLARED FACTS, applied to a build that exists.

  TWO DOORS REACH THIS. The prompt lane collects the facts on the create
  page and calls it a line after the row is inserted. The GALLERY lane
  collects the same facts after "Use this template" and calls it once the
  clone has carried the template's own shape - so the host's answer wins
  over the envelope's declaration, which is the whole reason it runs second
  there. Before this existed the gallery lane asked for none of them: a
  cloned event had no date, no place, no capacity and no audience rung
  while the prompt lane handed the builder all four.

  Every write goes through its column's one guarded writer, and every one is
  best-effort - a declaration is never worth failing a build over.

  Generation-time constraints (the look) are deliberately NOT here: they ride
  the job and die with it, so they belong to the lane that generates. A clone
  never runs intake and has none. THE PLACE VOTE WAS ONE and is not any more
  (GROUP-PICKS, 2026-09-13): the platform inserts the vote itself, so the
  declaration has to outlive the job and be settable from every door.
  """
  def apply_creation_declarations(build_id, user_id, opts) do
    # TEAMS-PLAN §2: "Host as" – FIRST, so the address, the look, the brand
    # and the starting place that follow are the team's.
    Autogenesis.Teams.declare_on_create(build_id, user_id, Keyword.get(opts, :declared_team))

    declared_lifecycle = Keyword.get(opts, :declared_lifecycle)
    declared_lifecycle_param = Keyword.get(opts, :declared_lifecycle_param)
    declared_audience = Keyword.get(opts, :declared_audience)
    declared_series_end = Keyword.get(opts, :declared_series_end)
    # ROUND-DAY-PLAN: who picks a day the declaration leaves open ([] = the
    # shape's own default, and nothing is written).
    day_by = Enum.filter([day_by: Keyword.get(opts, :declared_day_by)], &elem(&1, 1))

    if declared_lifecycle do
      # THE SHAPE AND ITS PARAMETER ARE TWO ANSWERS AND THE HOST CAN GIVE ONE.
      # The create sheet's chip declares "repeats" and the weekday picker
      # supplies the cadence, and until this ran through `settle_declaration/2`
      # a host who picked the chip and no weekday got a recurring event with no
      # cadence — nothing to project, so no row on the river, and the rail
      # docked it under TODAY as if it were a standing page. See the function's
      # own doc for why `tbd` is the honest write and why only this one shape
      # converts.
      # A REPEAT RE-DECLARED WITHOUT ITS CADENCE KEEPS THE ONE IT HAS. The wait
      # screen's "Runs until" is a second answer about the repeat and rides the
      # time shape; when the client does not hold the cadence it sends
      # `recurring` alone, and settling that would turn a weekly event into a
      # vote. Only an event that is ALREADY a repeat with a cadence is read — a
      # new build has no lifecycle, so the create doors settle exactly as before.
      #
      # MULTIDAY-PLAN: the same holds for a dated event. The wait screen's
      # "Last day" is a second answer about the days, and a client that sends
      # `dated` + `ends_on` without the first day must not blank the date.
      row = Sandbox.get_build(build_id)

      declared_lifecycle_param =
        case {declared_lifecycle, declared_lifecycle_param, row} do
          {l, nil, %{lifecycle: l, lifecycle_param: p}}
          when l in ["recurring", "dated"] and is_binary(p) and p != "" ->
            p

          _ ->
            declared_lifecycle_param
        end

      {lifecycle, param} =
        Sandbox.Build.settle_declaration(declared_lifecycle, declared_lifecycle_param)

      case {lifecycle, dated_last_day(param, declared_series_end, row)} do
        # MULTIDAY-PLAN §1: "Several days" — the first and the last day in ONE
        # write (`set_lifecycle/4`'s `last_day:`), so no reader ever sees the
        # event as one day between two writes. A declared value beats
        # anything intake later reads from the sentence: the job's lifecycle
        # settle keeps the row's span (`AI.effective_lifecycle/3`).
        {"dated", last} when is_binary(last) ->
          Sandbox.set_lifecycle(build_id, lifecycle, param, [last_day: last] ++ day_by)

        _ ->
          Sandbox.set_lifecycle(build_id, lifecycle, param, day_by)
      end

      # SERIES-END: the last day, through the SAME writer a host reaches
      # later rather than a second path into the column. Announce takes no
      # watermark here because there is no audience yet — a series created
      # WITH an end announces nothing, which is the watermark behaving
      # exactly as it does for every other fact at creation.
      #
      # Gated on the SETTLED shape, not the declared one: `lifecycle_changeset`
      # clears `lifecycle_end` on anything but a recurring event, so a series
      # that settled to `tbd` would take the write and drop it. The end date
      # comes back with the cadence, at the lock-in that supplies it.
      if lifecycle == "recurring" and is_binary(declared_series_end) do
        Sandbox.set_when(build_id, %{"ends_on" => declared_series_end})
      end
    end

    case declared_audience do
      "invite_only" ->
        Sandbox.set_visibility(build_id, "private", user_id)

      # TEAMS-PLAN §1: "anyone at lincoln.edu", to the domain the sheet named
      # or the host's first one. A host with none keeps the birth default.
      "domain" ->
        domain = Keyword.get(opts, :declared_audience_domain) || List.first(Autogenesis.DomainDoor.domains_for(user_id))
        if is_binary(domain), do: Sandbox.set_visibility(build_id, "domain", user_id, domain: domain)

      # "public" (an old client) and "link" are both the birth default.
      # (CREATE-PLAN §15's username gate for public went with the rung.)
      _ ->
        :ok
    end

    # HOST-PLAN §2: the declared details land on the row NOW (the builder's
    # DECLARED DETAILS note reads them from the row; the .ics/card/Rsvp
    # readers too). Best-effort — a bad field is dropped by the changeset,
    # never fatal to the build.
    #
    # PAST-PLAN §4: `retro` joins that map rather than taking a write of its
    # own — one set_event_details call is one watermark bump and one chance to
    # half-apply, which is the same reason carry_template_shape writes
    # archetype and channel together. It has to be merged rather than left to
    # the declared_details branch, because a past event declared with no
    # details at all is the common case and that branch would never run. And
    # it lands AFTER the lifecycle write above on purpose: the changeset
    # refuses `retro` on an event whose day has not passed, and the day it
    # judges is the one set_lifecycle just wrote.
    details =
      case Keyword.get(opts, :declared_details) do
        %{} = d -> d
        _ -> %{}
      end

    details =
      if Keyword.get(opts, :declared_retro) == true,
        do: Map.put(details, "retro", true),
        else: details

    if map_size(details) > 0 do
      # The creation doors are the one place the caller IS the owner, so the
      # device tag they carry is the event's own currency signal.
      where = [owner_locale: Keyword.get(opts, :owner_locale)]

      case Sandbox.set_event_details(build_id, details, where) do
        {:ok, _} ->
          :ok

        {:error, _} ->
          Sandbox.set_event_details(build_id, drop_invalid_details(build_id, details), where)
      end
    end

    # GROUP-PICKS: the place vote is a platform fact now, not a generation
    # hint that dies with the job — stored with the build, so the page can be
    # given its vote at any moment (Autogenesis.GroupPicks). A bare `true` from
    # create's old job-arg spelling is honoured too.
    case Keyword.get(opts, :declared_place_vote) do
      v when is_boolean(v) -> Autogenesis.GroupPicks.declare_place_vote(build_id, v)
      _ -> :ok
    end

    # Co-hosts named on the create sheet: invited as co-hosts (accounts get
    # the elevated invite; account-less addresses become plain participant
    # invites — the trust note). Best-effort, never fatal.
    for email <- Keyword.get(opts, :cohost_emails, []) do
      try do
        Autogenesis.Invites.send(build_id, user_id, email, as_cohost: true)
      rescue
        _ -> :ok
      end
    end

    :ok
  end

  # MULTIDAY-PLAN §1 — the last day a dated declaration writes, or nil for one
  # day. A declared end counts only when it lands AFTER the first day and
  # within `Build.max_span_days/0`: the changeset would refuse a longer span
  # with an error, and on this path that error would take the first day down
  # with it, so an impossible end is dropped here and the date still lands.
  # With no end declared, an event that ALREADY runs several days keeps its
  # length when the first day moves (`Occurrence.carried_end/2` — the rule
  # every date writer applies), so the wait screen's "When" cannot collapse a
  # weekend to its Friday.
  defp dated_last_day(param, declared_end, row) when is_binary(declared_end) do
    with %Date{} = first <- Autogenesis.Occurrence.date_of(param),
         %Date{} = last <- Autogenesis.Occurrence.date_of(declared_end),
         :gt <- Date.compare(last, first),
         true <- Date.diff(last, first) + 1 <= Sandbox.Build.max_span_days() do
      Date.to_iso8601(last)
    else
      _ -> dated_last_day(param, nil, row)
    end
  end

  defp dated_last_day(param, nil, %{lifecycle: "dated"} = row) when is_binary(param),
    do: Autogenesis.Occurrence.carried_end(row, param)

  defp dated_last_day(_param, _declared_end, _row), do: nil

  # WAIT-SCREEN FORM (2026-09-13) — TAKING AN ANSWER BACK.
  #
  # `apply_creation_declarations/3` drops empty values on purpose: a creation
  # door must never blank a column because a field was left empty. That left
  # the wait screen's form unable to say "no end time after all" or "any
  # plus-ones". So clearing is its own, narrower list, beside the one writer
  # rather than inside a channel: each named fact goes back to what an event
  # that never said it holds, through that column's own guarded writer.
  @clearable_facts ~w(end_time rsvp_deadline plus_ones_max join_url cost_per_person capacity start_time)

  @doc "Take named setup facts back to unsaid. Unknown names are ignored."
  def clear_declared_facts(build_id, keys) when is_integer(build_id) and is_list(keys) do
    keys = Enum.filter(keys, &is_binary/1)
    plain = Enum.filter(keys, &(&1 in @clearable_facts))

    if plain != [], do: Sandbox.set_event_details(build_id, Map.new(plain, &{&1, nil}))

    if "setting" in keys, do: Sandbox.set_event_details(build_id, %{"setting" => "unknown"})

    # THE WHOLE PLACE (owner, Sep 26 2026): the Where editor switching an
    # event to Online – an online event shows no physical place, and one left
    # on the row would still be announced, geocoded and put in the calendar.
    if "location" in keys, do: Sandbox.set_event_details(build_id, %{"location" => nil, "arrival_note" => nil})

    if "address" in keys do
      case Sandbox.get_build!(build_id).location do
        %{"address" => _} = loc ->
          Sandbox.set_event_details(build_id, %{"location" => Map.delete(loc, "address")})

        _ ->
          :ok
      end
    end

    # A series' end and a dated event's last day are the same column read two
    # ways, and `set_when/2` knows which from the row: either key takes it
    # back ("One day" again, or a repeat that runs on).
    if "series_end" in keys or "last_day" in keys,
      do: Sandbox.set_when(build_id, %{"ends_on" => nil})

    :ok
  end

  def clear_declared_facts(_build_id, _keys), do: :ok

  @doc false
  # Body of a generation job (was the create_from_prompt Task). Reloads the
  # build by id, runs the LLM pipeline, broadcasts the result. Crash handling is
  # attempt-aware: a transient failure reraises so Oban retries with backoff; the
  # final attempt degrades to a build_failed broadcast.
  def run_generation(
        %{"build_id" => build_id, "prompt" => prompt, "user_id" => user_id} = args,
        attempt,
        max_attempts
      ) do
    user_context = Map.get(args, "user_context") || %{}
    attachments = Map.get(args, "attachments") || []
    build = Sandbox.get_build!(build_id)

    # SUBJECT-MODEL CLARIFICATION plumbing (see pause_for_clarification/4):
    #   * declared_sm — the user's answer (resume args) or a previously stored
    #     value; when present, intake echoes it and generation never pauses.
    #   * auto_resume — the timed-fallback job. If the question was already
    #     answered (pending_question cleared), the answer's own job owns this
    #     build and the fallback must do NOTHING. Otherwise it adopts intake's
    #     best guess, clears the question, and proceeds — an unanswered
    #     question can never strand a build on "Building…".
    declared_sm = Map.get(args, "subject_model") || build.subject_model
    auto_resume? = Map.get(args, "auto_resume") == true

    cond do
      auto_resume? and is_nil(build.pending_question) ->
        :ok

      true ->
        build =
          if auto_resume? do
            {:ok, b} =
              Sandbox.update_build_question(build, %{
                pending_question: nil,
                subject_model: declared_sm
              })

            # The tile flips from "needs your answer" back to the building
            # spinner without waiting for the completion push.
            Phoenix.PubSub.broadcast(
              Autogenesis.PubSub,
              "user_builds_#{user_id}",
              {:build_labeled, b}
            )

            b
          else
            build
          end

        run_generation_with_build(
          build,
          prompt,
          user_id,
          user_context,
          attachments,
          args,
          declared_sm,
          attempt,
          max_attempts
        )
    end
  end

  defp run_generation_with_build(
         build,
         prompt,
         user_id,
         user_context,
         attachments,
         args,
         declared_sm,
         attempt,
         max_attempts
       ) do
    build_id = build.id
    clarified? = Map.get(args, "clarified") == true

    # Telemetry: WHERE a declared value came from (GenerationCost.
    # subject_model_source) — the user's tap, the 20s timeout's best guess,
    # or a previously stored declaration. nil lets AI attribute intake/none.
    sm_source_hint =
      cond do
        is_nil(declared_sm) -> nil
        clarified? and Map.get(args, "auto_resume") == true -> "timeout"
        clarified? -> "answer"
        true -> "stored"
      end

    try do
      processed = process_attachments(attachments)

      case AI.build_app(prompt, build_id, user_context, processed,
             owner_id: build.owner_id,
             library_actor_id: if(Sandbox.host?(build, user_id), do: user_id),
             library_request: prompt,
             subject_model: declared_sm,
             subject_model_source: sm_source_hint,
             clarified: clarified?,
             # Ask at most once per build: a resumed job (answered or timed
             # out) carries "clarified" and must never pause again.
             allow_clarification: is_nil(declared_sm) and not clarified?,
             # EVENTS PIVOT (creation contract): the declarations from the
             # create sheet, falling back to what's already on the build row
             # (a resumed/retried job re-reads the same truth). Intake echoes
             # a declared time shape instead of classifying; a declared
             # audience CONSTRAINS its subject-model read.
             declared_lifecycle: declared_lifecycle_opt(args),
             declared_audience: Map.get(args, "declared_audience"),
             # CREATE-PLAN §0 — the day where the host is (nil on any job
             # enqueued by an older client; intake falls back to UTC).
             today: Map.get(args, "today"),
             creator_zone: Map.get(args, "creator_zone"),
             declared_place_vote: Map.get(args, "declared_place_vote") == true,
             # A reframe answer riding a resumed job ("daily_reminder" /
             # "weekly_reminder" / "as_asked"); nil on first runs.
             reframe_choice: Map.get(args, "reframe_choice")
           ) do
        # SUBJECT-MODEL PAUSE: intake couldn't confidently classify who uses
        # this app, and guessing wrong is migration-hard. Persist the question,
        # ask the owner (one tap), and schedule the best-guess fallback. No
        # generation tokens were spent.
        {:needs_clarification, question} ->
          pause_for_clarification(build, user_id, args, question)
        # INTAKE DECLINE: refused before any generation tokens were spent
        # (out-of-capability or unwanted request). The friendly reason rides
        # the normal build_failed push so the client shows it as-is.
        {:declined, reason} ->
          fresh_build = Sandbox.get_build!(build_id)
          mark_failed(fresh_build, user_id)
          # A decline is an answer, not a failure: asking the same thing again
          # gets the same answer, so there is nothing to try again.
          Sandbox.Store.put_quiet(build_id, @creation_job_key, %{"declined" => true})

          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "user_builds_#{user_id}",
            {:build_failed, "bad_code", reason, fresh_build}
          )

          :ok

        raw_json when is_binary(raw_json) ->
          seed_csv_collections(build_id, processed)
          record_attachment_manifest(build_id, attachments)
          raw_json = inject_location_into_json(raw_json, user_context)
          # A media link pasted into the request, resolved into its card
          # (Autogenesis.MediaSeeds). Fail-open.
          raw_json = Autogenesis.MediaSeeds.resolve_json(raw_json)

          # Persist the topology this build was actually generated under
          # (declared answer, or intake's confident classification) so every
          # later evolve/fix prompt and validator reads the same ground truth.
          persist_declared_subject_model(build_id)

          fresh_build = Sandbox.get_build!(build_id)

          # PERSIST HERE, IN THE JOB — exactly once. It used to happen in the user
          # channel's handle_info, which runs in EVERY subscribed socket process
          # (a second device / a forgotten web tab), double-persisting versions and
          # double-running smoke_refine (and its fix_code LLM bill). Channels now
          # receive the already-persisted result and only push it.
          msg =
            case finalize_generation(raw_json, fresh_build) do
              {:build_complete, final_json, b} ->
                put_build_note(b.id, Process.get(:gen_note) || [], Process.get(:gen_desk))
                track_build_note(b.id, user_id, true)
                {:build_persisted, persist_generated(b, final_json, user_id)}

              {:build_failed, bad_json, message, b} ->
                mark_failed(b, user_id)
                # Nothing came of the slot, so it is given back.
                Autogenesis.SpamGuard.refund_generation_quota(:builds, user_id)
                # UX-AUDIT-8 M2: and the host hears, connected or not.
                notify_generation_failed(b, message)
                {:build_failed, bad_json, message, b}
            end

          persist_suggestions(build_id, Process.get(:gen_suggestions) || [])

          Logger.info(
            "Builds: broadcasting #{elem(msg, 0)} for build #{build_id} to user_builds_#{user_id}"
          )

          Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_builds_#{user_id}", msg)
          :ok
      end
    rescue
      e -> handle_build_crash(:generate, build, user_id, e, attempt, max_attempts, __STACKTRACE__)
    end
  end

  # Retry on transient crashes (reraise → Oban backoff); on the last attempt — or
  # once the EXPENSIVE work is already done — stop retrying and mark failed.
  defp handle_build_crash(kind, build, user_id, error, attempt, max_attempts, stacktrace) do
    # If a generation_costs row already exists, the model has already run and been
    # paid for this build. A crash now is downstream (or the app is just too hard
    # to generate); re-running would re-spend the whole LLM bill and minutes of
    # latency for a usually-deterministic failure. So only retry crashes that
    # happen BEFORE generation (cheap pre-LLM transients).
    already_generated? = generation_recorded?(build.id)

    if attempt < max_attempts and not already_generated? do
      Logger.warning(
        "Build #{build.id} #{kind} attempt #{attempt}/#{max_attempts} crashed pre-generation: #{Exception.message(error)} — retrying"
      )

      reraise error, stacktrace
    else
      Logger.error(
        "Build #{build.id} #{kind} failed permanently (attempt #{attempt}, already_generated=#{already_generated?}): #{Exception.message(error)}"
      )

      Autogenesis.BuildFailure.record(%{
        build_id: build.id,
        kind: to_string(kind),
        stage: "crash",
        reason: Exception.message(error),
        attempt: attempt
      })

      msg =
        case kind do
          :generate ->
            {:ok, updated} = Sandbox.update_build(build, %{raw_code: "bad_code"})
            Autogenesis.SpamGuard.refund_generation_quota(:builds, user_id)
            # UX-AUDIT-8 M2: the crash path too. It runs after the retries are
            # spent, which is the slowest failure there is and so the likeliest
            # to be missed.
            notify_generation_failed(updated, @failed_words)
            {:build_failed, "bad_code", @failed_words, updated}

          :evolve ->
            {:evolution_failed, "bad_code", "Something went wrong making that change – try again.", build}
        end

      Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_builds_#{user_id}", msg)
      :ok
    end
  end

  # ====================================================================
  # SUBJECT-MODEL CLARIFICATION (pause → ask → resume)
  # ====================================================================

  # How long the question may sit unanswered before the timed fallback proceeds
  # with intake's best guess. Deliberately TIGHT: the asker is almost always
  # still watching the tile they just created, so a real answer lands in
  # seconds — and anyone who already walked away should get an app, not a
  # stalled placeholder. The client renders this as a live countdown on the
  # sheet (timeout_seconds/expires_at below) and resolves itself at zero, so
  # the deadline reads as a design decision rather than a silent give-up.
  @clarify_timeout_seconds 20

  # Persist the question on the build (survives restarts — list_builds re-shows
  # it), tell the owner's launcher, and schedule the best-guess fallback job.
  # The stored "resume" args are exactly what answer_build_question needs to
  # re-enqueue generation; ChannelSerializers strips them from wire payloads.
  defp pause_for_clarification(build, user_id, args, question) do
    now = DateTime.utc_now()

    q =
      question
      |> Map.put("asked_at", DateTime.to_iso8601(now))
      # The countdown contract: the client renders a live timer from these and
      # closes the sheet at zero (the fallback job fires server-side at the
      # same moment). expires_at is authoritative; timeout_seconds is the
      # skew-proof fallback for clients that can't trust their clock.
      |> Map.put("timeout_seconds", @clarify_timeout_seconds)
      |> Map.put("expires_at", DateTime.to_iso8601(DateTime.add(now, @clarify_timeout_seconds, :second)))
      |> Map.put("resume", %{
        "user_context" => Map.get(args, "user_context") || %{},
        "attachments" => Map.get(args, "attachments") || []
      })

    {:ok, updated} = Sandbox.update_build_question(build, %{pending_question: q})

    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "user_builds_#{user_id}",
      {:build_question, updated}
    )

    # The timed fallback adopts the question's best guess UNDER ITS OWN KIND:
    # a subject-model question resumes with the topology guess, a reframe
    # question resumes building the request as asked (the courtesy expired,
    # nothing is refused). Putting a reframe answer under "subject_model"
    # would quietly promote a chip id into a topology column.
    fallback_key =
      case question["kind"] do
        "reframe" -> "reframe_choice"
        _ -> "subject_model"
      end

    resume_generation_args(updated, user_id)
    |> Map.put("auto_resume", true)
    |> Map.put(fallback_key, question["best_guess"])
    |> Autogenesis.Workers.BuildRunner.new(schedule_in: @clarify_timeout_seconds)
    |> Oban.insert()

    :ok
  end

  @doc """
  The BuildRunner args that resume a paused generation for `build`, minus the
  subject-model decision itself. Used by the answer path (user_channel) and the
  timed fallback; both add "subject_model" and the resume markers on top.
  """
  def resume_generation_args(build, user_id) do
    resume =
      case build.pending_question do
        %{"resume" => %{} = r} -> r
        _ -> %{}
      end

    %{
      "build_id" => build.id,
      "prompt" => build.prompt,
      "user_id" => user_id,
      "user_context" => Map.get(resume, "user_context") || %{},
      "attachments" => Map.get(resume, "attachments") || [],
      "clarified" => true
    }
  end

  @doc """
  Answer a pending subject-model question: store the choice, clear the
  question, and re-enqueue generation with the declared topology. `choice`
  "auto" adopts intake's best guess (the "You choose" chip). Returns
  {:ok, build} or {:error, reason} (`:no_pending_question` when the timed
  fallback already proceeded — the client shows "already building").
  """
  def answer_clarification(build_id, user_id, choice) do
    build = Sandbox.get_build!(build_id)

    cond do
      build.owner_id != user_id ->
        {:error, :not_owner}

      not is_map(build.pending_question) ->
        {:error, :no_pending_question}

      Map.get(build.pending_question, "kind") == "reframe" ->
        answer_reframe(build, user_id, choice)

      true ->
        chosen =
          case choice do
            "auto" -> Map.get(build.pending_question, "best_guess")
            c -> c
          end

        with {:ok, updated} <-
               Sandbox.update_build_question(build, %{
                 pending_question: nil,
                 subject_model: chosen
               }) do
          resume_generation_args(build, user_id)
          |> Map.put("subject_model", chosen)
          |> Autogenesis.Workers.BuildRunner.new()
          |> Oban.insert()

          {:ok, updated}
        end
    end
  end

  # REFRAME answer (events pivot): the user picked the reminder version — or
  # stood by the original ask. Never touches subject_model (the chip id is
  # not a topology). An accepted reminder also declares the time shape here,
  # so the resumed job stamps lifecycle "recurring" before intake even runs —
  # the same declared-beats-classified precedence as the create sheet.
  defp answer_reframe(build, user_id, choice) do
    chosen =
      case choice do
        c when c in ~w(daily_reminder weekly_reminder as_asked) -> c
        "auto" -> Map.get(build.pending_question, "best_guess") || "as_asked"
        _ -> "as_asked"
      end

    with {:ok, updated} <- Sandbox.update_build_question(build, %{pending_question: nil}) do
      base =
        resume_generation_args(build, user_id)
        |> Map.put("reframe_choice", chosen)

      args =
        case chosen do
          "daily_reminder" ->
            base
            |> Map.put("declared_lifecycle", "recurring")
            |> Map.put("declared_lifecycle_param", "daily")

          "weekly_reminder" ->
            # No dow declared — intake fills weekly:<dow> only when the
            # request names a day (see the reframe note it receives).
            Map.put(base, "declared_lifecycle", "recurring")

          _ ->
            base
        end

      args
      |> Autogenesis.Workers.BuildRunner.new()
      |> Oban.insert()

      {:ok, updated}
    end
  end

  # After a successful generation, write the topology the build actually ran
  # under (Process-stashed by AI.build_app) onto the row — and clear any stale
  # question. No-op when generation never classified (legacy builds).
  defp persist_declared_subject_model(build_id) do
    case Process.get(:gen_subject_model) do
      sm when is_binary(sm) ->
        b = Sandbox.get_build!(build_id)

        if b.subject_model != sm or b.pending_question != nil do
          Sandbox.update_build_question(b, %{subject_model: sm, pending_question: nil})
        end

        :ok

      _ ->
        :ok
    end
  rescue
    # Telemetry-grade write — never let it take down a finished build.
    _ -> :ok
  end

  # Evolve-side twin of persist_declared_subject_model/1: only writes when the
  # evolve intake explicitly RE-declared the topology (rare). Best-effort.
  defp persist_subject_model_change(build_id) do
    case Process.get(:gen_subject_model_changed) do
      sm when is_binary(sm) ->
        b = Sandbox.get_build!(build_id)
        Sandbox.update_build_question(b, %{subject_model: sm})
        :ok

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  # True once the model has run for this build — used to make crash retries skip
  # the already-paid-for generation.
  #
  # TWO signals, because the cost row alone was not enough. generation_costs is
  # written at the very END of the pipeline, so a crash in repair or validation —
  # which is where crashes actually happen — left no row, reported itself as a
  # cheap "pre-generation" transient, and re-spent the whole model bill: the exact
  # outcome this guard exists to prevent. AI.track_usage/1 now stamps "llm_spent"
  # on the first main-lane turn, which closes that window; the cost row stays as
  # the backstop for builds that predate the marker.
  defp generation_recorded?(build_id) when is_integer(build_id) do
    llm_spent?(build_id) or cost_row_exists?(build_id)
  end

  defp generation_recorded?(_), do: false

  defp llm_spent?(build_id) do
    Autogenesis.Sandbox.Store.get_raw(build_id, "llm_spent") != nil
  rescue
    _ -> false
  end

  defp cost_row_exists?(build_id) do
    case Autogenesis.Repo.query("SELECT 1 FROM generation_costs WHERE build_id = $1 LIMIT 1", [
           build_id
         ]) do
      {:ok, %{rows: [_ | _]}} -> true
      _ -> false
    end
  rescue
    _ -> false
  end

  # ====================================================================
  # PROMPT ATTACHMENTS
  # ====================================================================

  @max_images 3
  @max_csvs 2
  @max_pdfs 1

  # One bad field must not lose the rest: keep only the details that pass
  # the changeset on their own.
  defp drop_invalid_details(build_id, details) do
    build = Sandbox.get_build!(build_id)

    details
    |> Enum.filter(fn {k, v} ->
      Autogenesis.Sandbox.Build.details_changeset(build, %{k => v}).valid?
    end)
    |> Map.new()
  end

  # The declared time shape riding the BuildRunner job args, shaped for
  # AI.build_app ({lifecycle, param} | nil). Args-only on purpose: the build
  # ROW's lifecycle may be intake's own past classification (a crash retry
  # after set_lifecycle ran), and echoing that back as if the USER declared
  # it would quietly promote a guess into ground truth.
  defp declared_lifecycle_opt(args) do
    case Map.get(args, "declared_lifecycle") do
      l when is_binary(l) and l != "" -> {l, Map.get(args, "declared_lifecycle_param")}
      _ -> nil
    end
  end

  # Turn raw attachment descriptors (%{"kind", "url", "name"}) into processed
  # attachments for the AI call. Each failure becomes {:note, message} so the
  # generated app can mention the file couldn't be used instead of crashing
  # the build. Images and PDFs keep their file_url so the LLM can ALSO embed
  # them in the app (Image component / a "view document" Link) when the user
  # wants the file IN the app rather than as reference.
  defp process_attachments(attachments) when is_list(attachments) do
    grouped = attachments |> Enum.filter(&is_map/1) |> Enum.group_by(& &1["kind"])

    processed_images =
      (grouped["image"] || [])
      |> Enum.take(@max_images)
      |> Enum.map(fn att ->
        case Autogenesis.Uploads.fetch_attachment(att["url"], "image") do
          {:ok, %{bytes: bytes, media_type: mt}} ->
            %{
              kind: :image,
              media_type: mt,
              data: Base.encode64(bytes),
              name: att["name"],
              url: att["url"]
            }

          {:error, msg} ->
            %{kind: :note, text: "Image '#{att["name"]}' could not be used: #{msg}"}
        end
      end)

    processed_pdfs =
      (grouped["pdf"] || [])
      |> Enum.take(@max_pdfs)
      |> Enum.map(fn att ->
        case Autogenesis.Uploads.fetch_attachment(att["url"], "pdf") do
          {:ok, %{bytes: bytes}} ->
            b64 = Base.encode64(bytes)

            # The build loop is Cerebras-only and its models can't read PDF
            # document blocks — the content travels as a Haiku transcript
            # instead (one call per FILE ever, cached by URL; repeat builds
            # and every tool-loop turn reuse the text for free). On a
            # transcription failure, fall back to the raw document block:
            # the Anthropic backend can still read it, and the Cerebras path
            # drops it with its own warning while keeping the hosted URL.
            case Autogenesis.PdfTranscripts.get_or_transcribe(att["url"], b64, att["name"]) do
              {:ok, transcript} ->
                %{kind: :pdf, transcript: transcript, name: att["name"], url: att["url"]}

              {:error, _reason} ->
                %{kind: :pdf, data: b64, name: att["name"], url: att["url"]}
            end

          {:error, msg} ->
            %{kind: :note, text: "PDF '#{att["name"]}' could not be used: #{msg}"}
        end
      end)

    processed_csvs =
      (grouped["csv"] || [])
      |> Enum.take(@max_csvs)
      |> Enum.map(fn att ->
        with {:ok, %{bytes: bytes}} <- Autogenesis.Uploads.fetch_attachment(att["url"], "csv"),
             {:ok, parsed} <- Autogenesis.CsvIngest.parse(bytes) do
          %{kind: :csv, name: collection_name(att["name"]), parsed: parsed, url: att["url"]}
        else
          {:error, msg} ->
            %{kind: :note, text: "Dataset '#{att["name"]}' could not be used: #{msg}"}
        end
      end)

    processed_images ++ processed_pdfs ++ processed_csvs
  end

  defp process_attachments(_), do: []

  # Per-build attachment manifest: every file a build was given, with when.
  # This is the "files belong to builds" record — used for future retention
  # cleanup and for showing "data sources" in the app's settings.
  defp record_attachment_manifest(_build_id, []), do: :ok

  defp record_attachment_manifest(build_id, descriptors) do
    existing =
      case Sandbox.Store.get_raw(build_id, "attachments_manifest", []) do
        list when is_list(list) -> list
        _ -> []
      end

    stamped =
      Enum.map(descriptors, fn d ->
        Map.put(d, "attached_at", DateTime.utc_now() |> DateTime.to_iso8601())
      end)

    Sandbox.Store.put(build_id, "attachments_manifest", Enum.take(existing ++ stamped, 50))
    :ok
  end

  # Collection name from the filename: "Q3 Sales (final).csv" → "q3_sales_final".
  defp collection_name(filename) do
    base =
      (filename || "data")
      |> Path.basename()
      |> Path.rootname()
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "_")
      |> String.trim("_")
      |> String.slice(0, 40)

    if base == "", do: "data", else: base
  end

  defp seed_csv_collections(build_id, processed) do
    for %{kind: :csv, name: name, parsed: parsed} <- processed do
      # Row-per-record storage: appends are O(rows added), never an array
      # rewrite. Evolve-time uploads naturally append to the existing set.
      total = Autogenesis.Collections.append_rows(build_id, name, parsed.rows)

      Logger.info(
        "Builds: seeded collection '#{name}' (+#{length(parsed.rows)} rows, total #{total}) for build #{build_id}"
      )
    end

    :ok
  end

  # ====================================================================
  # SCHEDULED ACTIONS — sync the AST's declarations into the Store, where
  # Workers.ScheduleRunner picks them up. Called whenever raw_code changes
  # (generation, evolution, version switch, template clone). Preserves each
  # entry's last_run_at across re-syncs so cadence doesn't reset on evolve.
  # ====================================================================

  def sync_schedules(build_id, raw_json) when is_binary(raw_json) do
    case Jason.decode(raw_json) do
      {:ok, ast} when is_map(ast) ->
        # SCHEDULED ACTIONS are PER-SURFACE (Phase 3b): the base (internal) tree
        # and each audience fork may each declare their own scheduled_actions,
        # and every registered entry is tagged with the surface it runs on so
        # ScheduleRunner fires it back into that surface's isolated state row.
        # (Before surfaces were isolated,
        # forks SHARED runtime state, so registering only the base tree was
        # correct — that constraint is gone.)
        sync_schedules_from_ast(build_id, ast)

        # Date-based reminder triggers stay on the base (internal) tree: they
        # fire off shared topic collections via the ReminderSweeper, which is
        # not surface-partitioned.
        sync_reminders_from_ast(build_id, Autogenesis.Audiences.base(ast))

        # Pulse template (events pivot: the home rail's one headline stat) —
        # same persist-time indexing pattern; the StateServer resolves it
        # against live state on every write.
        # STATS-PLAN §2.1 — the outcome's one page-facing number. Persist-time
        # rather than indexed like the rows above: the target is a BUILD column
        # that only the host can change, so there is nothing to sweep for. This
        # covers a fresh generation and a clone; `Sandbox.set_event_details/2`
        # covers every later edit. The build is loaded ONCE here and its outcome
        # kind rides into the pulse index, which needs it to tell a money target
        # from a headcount one and must never load a build itself.
        build = Sandbox.get_build(build_id)

        Autogenesis.Pulse.sync_from_ast(
          build_id,
          Autogenesis.Audiences.base(ast),
          if(is_map(build), do: Autogenesis.Outcome.kind_for(build))
        )

        case build do
          %{} = b -> Autogenesis.Outcome.mirror_goal(b)
          _ -> :ok
        end

      _ ->
        :ok
    end
  end

  def sync_schedules(_, _), do: :ok

  # WHERE THE DATED ROWS LIVE: a durable collection, or a $state array.
  #
  # `due` was collection-only until Sep 2026, and that made a whole class of
  # event impossible to EXEMPLIFY: a template clone does not seed collections,
  # so a template must bake its rows into $state — and a template with baked
  # rows could therefore never ship a working reminder. Both halves were in the
  # doctrine, nothing joined them, and the corpus quietly taught that reminders
  # are something other people's events have. Reminding is the manager's whole
  # job, so that was the wrong thing to teach.
  #
  # "collection" wins when both are given: it is the older spelling and the one
  # AutomationRouter writes.
  defp due_rows(%{"collection" => c}) when is_binary(c), do: {"collection", c}

  defp due_rows(%{"source" => s}) when is_binary(s) do
    # A bare top-level state key, the same spelling derived_keys use. A path
    # would be a second addressing grammar for no gain.
    key = s |> String.trim() |> String.replace_prefix("$state.", "")
    if key != "" and not String.contains?(key, "."), do: {"source", key}, else: nil
  end

  defp due_rows(_), do: nil

  # Index the AST's date-based "due" triggers into the build's Store so the
  # ReminderSweeper can find them without scanning every build's raw_code.
  defp sync_reminders_from_ast(build_id, ast) do
    entries =
      case Map.get(ast, "triggers") do
        list when is_list(list) ->
          list
          |> Enum.with_index()
          |> Enum.flat_map(fn {trig, idx} ->
            with true <- is_map(trig),
                 %{} = due <- trig["due"],
                 {where_key, where} when is_binary(where) <- due_rows(due),
                 field when is_binary(field) <- due["field"],
                 do_actions when is_list(do_actions) and do_actions != [] <- trig["do"] do
              [
                %{
                  "idx" => idx,
                  where_key => where,
                  "field" => field,
                  "within_minutes" => due["within_minutes"] || 1440,
                  "created_at" => trig["created_at"],
                  "do" => do_actions
                }
              ]
            else
              _ -> []
            end
          end)
          |> Enum.take(10)

        _ ->
          []
      end

    # Preserve the user's pause/retime (set via the Automations panel) across
    # re-syncs, keyed by trigger index — same idea as last_run_at on schedules.
    existing =
      case Sandbox.Store.get_raw(build_id, "reminders", %{"entries" => []}) do
        %{"entries" => list} when is_list(list) -> Map.new(list, fn e -> {e["idx"], e} end)
        _ -> %{}
      end

    merged =
      Enum.map(entries, fn e ->
        prev = Map.get(existing, e["idx"], %{})

        e
        |> Map.put("enabled", Map.get(prev, "enabled", true))
        |> Map.put("within_minutes_override", Map.get(prev, "within_minutes_override"))
        # Preserve a user's soft-delete across re-syncs so a removed reminder
        # stays removed (and disabled) instead of coming back from the AST.
        |> Map.put("removed", Map.get(prev, "removed", false))
        # Keep the SET time stable across re-syncs (the AST may lose it on evolve).
        |> Map.put("created_at", e["created_at"] || Map.get(prev, "created_at"))
      end)

    Sandbox.Store.put(build_id, "reminders", %{"entries" => merged})
    :ok
  end

  defp sync_schedules_from_ast(build_id, ast) do
    # Walk the base tree (surface "internal") plus every audience fork, pulling
    # each surface's OWN scheduled_actions and stamping entries with that
    # surface. ≤5 per surface (the per-tree validation cap). A linked surface
    # (absent fork) renders the base tree and so contributes no schedules of its
    # own — it is not walked here.
    surfaces = [{"internal", Autogenesis.Audiences.base(ast)} | fork_surfaces(ast)]

    entries =
      Enum.flat_map(surfaces, fn {surface, tree} ->
        case Map.get(tree, "scheduled_actions") do
          list when is_list(list) ->
            list
            |> Enum.filter(fn e ->
              # Either cadence shape registers: rolling (every_minutes) or
              # clock-aligned (at_minute, owner-local — ScheduleValidator
              # bounds both). This gate requiring every_minutes was the second
              # half of the at_minute drift: even a validator-accepted clock
              # entry would have been silently dropped at sync.
              is_map(e) and is_binary(e["id"]) and is_binary(e["action_id"]) and
                (is_integer(e["every_minutes"]) or is_integer(e["at_minute"]))
            end)
            |> Enum.take(5)
            |> Enum.map(fn e -> Map.put(e, "surface", surface) end)

          _ ->
            []
        end
      end)

    # Preserve per-entry user state (last_run_at, pause/retime, soft-delete)
    # across re-syncs, keyed by {surface, id}: a fork copied from the base can
    # carry a schedule with the SAME id, and the two are independent per-surface
    # automations. Legacy rows without a surface are internal, so an existing My
    # Page schedule keeps its cadence.
    existing =
      case Sandbox.Store.get_raw(build_id, "schedules", %{"entries" => []}) do
        %{"entries" => list} when is_list(list) ->
          Map.new(list, fn e -> {{e["surface"] || "internal", e["id"]}, e} end)

        _ ->
          %{}
      end

    merged =
      Enum.map(entries, fn e ->
        prev = Map.get(existing, {e["surface"], e["id"]}, %{})

        e
        |> Map.put("last_run_at", Map.get(prev, "last_run_at"))
        # Preserve the user's pause/retime (Automations panel) across re-syncs:
        # enable state, interval override, and time-of-day schedule.
        |> Map.put("enabled", Map.get(prev, "enabled", true))
        |> Map.put("every_minutes_override", Map.get(prev, "every_minutes_override"))
        # Keep the SET time stable across re-syncs (AST may lose it on evolve).
        |> Map.put("created_at", e["created_at"] || Map.get(prev, "created_at"))
        # Preserve a user's soft-delete across re-syncs so a removed schedule
        # stays removed (and disabled) instead of coming back from the AST.
        |> Map.put("removed", Map.get(prev, "removed", false))
        |> put_if_present(prev, "at_minute")
        |> put_if_present(prev, "tz_offset")
        |> put_if_present(prev, "days")
      end)

    Sandbox.Store.put(build_id, "schedules", %{"entries" => merged})
    :ok
  end

  # Each forked audience surface as {surface_name, surface_tree}. Absent
  # (linked) surfaces are skipped — they render the base tree and register no
  # schedules of their own.
  defp fork_surfaces(ast) do
    ast
    |> Autogenesis.Audiences.forks()
    |> Enum.map(fn {surface, tree} -> {surface, tree} end)
  end

  # Copy a user-override key from the previous entry only if it was set, so we
  # don't stamp nil keys onto entries that were never customized.
  defp put_if_present(entry, prev, key) do
    case Map.get(prev, key) do
      nil -> entry
      val -> Map.put(entry, key, val)
    end
  end

  defp finalize_generation(raw_json, build) do
    case Jason.decode(raw_json) do
      # The generator gave up (validation/circuit-breaker fallback). Treat it as
      # a failed build — not a successful one with placeholder content.
      {:ok, %{"__build_failed__" => true}} ->
        {:build_failed, raw_json,
         "This idea was too complex to build. Try simplifying your prompt.", build}

      {:ok, _ast} ->
        {:build_complete, raw_json, build}

      {:error, _reason} ->
        fixed = AI.fix_code(raw_json, "Invalid JSON format")

        case Jason.decode(fixed) do
          {:ok, _ast} ->
            {:build_complete, fixed, build}

          {:error, _reason} ->
            {:build_failed, fixed, @failed_words, build}
        end
    end
  end

  # How many times a post-mount SmokeCheck issue may bounce to fix_code before
  # we ship with a graceful degrade. >0 because build QUALITY beats latency, but
  # bounded so a stubborn issue can't loop forever (each attempt is an LLM call
  # + a re-mount, which re-runs on_mount fetches).
  @smoke_max_attempts 2

  def persist_generated(build, raw_json, user_id) do
    # NOTE: no :builds list here. The only consumer is the {:build_persisted, _}
    # broadcast → user_channel handle_info → S.full_state/1, which never reads
    # :builds — so computing it was a full DISTINCT+JOIN thrown away every build.
    # The client refreshes its own launcher via its `list_builds` message after
    # build_complete. (If we ever want to skip that round-trip, add the summaries
    # to full_state AND update the client — don't resurrect this dead key.)
    # Cross-surface semantic lint (never blocks — see persist_evolution).
    Autogenesis.SurfaceConsistency.log(build.id, raw_json)

    # GROUP-PICKS: the votes the event owes go in HERE, at the one write every
    # generated page passes through, re-reading the row — so "the group picks"
    # said on the wait screen while the model was still writing lands too.
    raw_json = Autogenesis.GroupPicks.ensure_generated(build.id, raw_json)

    # And the theme the host chose on the wait screen, over the one generation
    # picked (Autogenesis.DeclaredTheme) — declared beats inferred, per token.
    raw_json = Autogenesis.DeclaredTheme.apply_generated(build.id, raw_json)

    smoke_refine(build, raw_json, user_id, 0)
  end

  # Mount the freshly generated/evolved AST against its REAL first state and run
  # SmokeCheck. If it surfaces a problem the renderer can't paper over (empty
  # primary data, blank hero, missing root), send it to fix_code — that's a real
  # quality bug the model should fix, not something to band-aid. Loop until clean
  # or the attempt budget is spent; only THEN degrade deterministically (clear
  # runtime error blobs, which fix_code can't repair anyway).
  # opts:
  #   * smoke: :no_llm — run the smoke pass but NEVER call fix_code; issues
  #     degrade deterministically on the first pass (the quick-publish path
  #     for node-op-only drafts: their diffs are platform-authored, so any
  #     surviving smoke issue is pre-existing, not something the op caused —
  #     burning an LLM loop on it would just make "paste a card" take 30s).
  defp smoke_refine(build, raw_json, user_id, attempt, opts \\ []) do
    {:ok, updated} = Sandbox.update_build(build, %{raw_code: raw_json})
    sync_schedules(build.id, raw_json)
    # `updated` already IS the fresh build (raw_code == raw_json just written), and
    # load_state only reads .raw_code/.id — so re-finding it in a full DISTINCT+JOIN
    # list_builds was pure waste. This runs inside the fix_code retry recursion, so
    # dropping it saves 1–3 of that query per generation.

    # SURFACE-AWARE SHIP (Phase 6r3): the evolve targeted a specific audience
    # surface — mount and smoke-check THAT surface, not "internal" by default.
    # Before this, a forked-surface evolve remounted the internal state, never
    # ran the evolved fork's on_mount (its data arrived only on the client's
    # backstop re-pull), and SmokeCheck walked the base tree against internal
    # state — checking the surface that DIDN'T change while the one that did
    # shipped unchecked. A linked/unknown audience resolves to "internal", so
    # ordinary apps and internal evolves are byte-identical to the old path.
    audience = Keyword.get(opts, :audience) || "internal"
    surface_ns = Autogenesis.Audiences.state_namespace(decode_ast(raw_json), audience)

    result =
      load_state(updated, user_id, %{}, surface: surface_ns)

    # Smoke the tree that backs the mounted surface (the fork for private/
    # external, the base for internal).
    check_tree = Autogenesis.Audiences.tree_for_namespace(result.ast, surface_ns)
    issues = Autogenesis.SmokeCheck.run(check_tree, result.state)

    Sandbox.Store.put(build.id, "smoke_report", %{
      "issues" => issues,
      "checked_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "attempt" => attempt,
      "surface" => surface_ns
    })

    max_attempts =
      if Keyword.get(opts, :smoke) == :no_llm, do: 0, else: @smoke_max_attempts

    cond do
      issues == [] ->
        result

      # REGRESSION GUARD. A repair that made the app WORSE is not a repair.
      # finalize_ast has had this for the validator loop (:gen_fix_prev); the
      # smoke loop never did, so a fix that traded one issue for three shipped
      # the three. Revert to the pre-fix document and degrade on that instead.
      regressed?(opts, issues) ->
        Logger.warning(
          "SmokeCheck: fix attempt #{attempt} REGRESSED build #{build.id} " <>
            "(#{Keyword.get(opts, :prev_issue_count)} issue(s) -> #{length(issues)}) — " <>
            "reverting to the pre-fix AST."
        )

        smoke_refine(
          build,
          Keyword.fetch!(opts, :prev_json),
          user_id,
          max_attempts,
          Keyword.drop(opts, [:prev_issue_count, :prev_json])
        )

      attempt >= max_attempts ->
        degrade_in_place(build, result, surface_ns, issues, "after #{attempt} fix attempt(s)")

      true ->
        Logger.info(
          "SmokeCheck: #{length(issues)} issue(s) on build #{build.id} → fix_code " <>
            "(attempt #{attempt + 1}): #{Enum.map_join(issues, " | ", & &1["detail"])}"
        )

        current_json = Jason.encode!(result.ast)

        case smoke_fix(current_json, issues) do
          {:ok, fixed} ->
            smoke_refine(
              build,
              fixed,
              user_id,
              attempt + 1,
              # raw_json, NOT current_json: the revert target has to be the
              # exact document persisted at the top of this call, not a
              # re-encode of the mounted (possibly full-doc) view of it.
              opts
              |> Keyword.put(:prev_json, raw_json)
              |> Keyword.put(:prev_issue_count, length(issues))
            )

          :keep ->
            # The repair could not be produced. SHIP WHAT WE HAVE — see
            # smoke_fix/2. Degrade IN PLACE rather than recursing: raw_code
            # already holds this exact document, and re-persisting
            # Jason.encode!(result.ast) would write back a DERIVED view over the
            # bytes we were handed.
            degrade_in_place(build, result, surface_ns, issues, "after a failed repair")
        end
    end
  rescue
    e ->
      Logger.error("smoke_refine failed for build #{build.id}: #{Exception.message(e)}")

      load_state(Sandbox.get_build!(build.id), user_id, %{})
  end

  # Ship the app we already have. Clears runtime error blobs so bound views fall
  # back to their empty-state instead of rendering garbage, and touches nothing
  # else — the AST on disk is the validated one and stays that way.
  defp degrade_in_place(build, result, surface_ns, issues, why) do
    {state2, changed?} = Autogenesis.SmokeCheck.clear_error_blobs(result.state)

    if changed? do
      # Write back to the SAME surface row the mount used — clearing error
      # blobs of a fork's state must not overwrite the internal row.
      Autogenesis.Builds.StateServer.update_on(build.id, surface_ns, fn _ ->
        {state2, state2}
      end)
    end

    Logger.warning(
      "SmokeCheck: #{length(issues)} issue(s) remain for build #{build.id} #{why}: " <>
        Enum.map_join(issues, " | ", & &1["detail"])
    )

    %{result | state: state2}
  end

  defp regressed?(opts, issues) do
    case Keyword.get(opts, :prev_issue_count) do
      n when is_integer(n) -> Keyword.has_key?(opts, :prev_json) and length(issues) > n
      _ -> false
    end
  end

  # Produce a repair for the smoke issues, or :keep to ship the current AST.
  #
  # TWO THINGS THIS EXISTS TO ENFORCE.
  #
  # 1. A QUALITY PASS MUST NEVER DESTROY A VALID APP. By the time we get here
  #    the AST has passed all twelve validators, been persisted, had its
  #    collections seeded and its on_mount run. SmokeCheck findings are polish:
  #    a blank hero, a list with no rows yet. But AI.fix_code returns
  #    fallback_ast() — the "__build_failed__" placeholder — on ANY LLM error,
  #    and the old code wrote that straight over raw_code. A model timeout
  #    therefore replaced a working app with "Whoa, that's a complex idea!",
  #    and finalize_generation (which only sees the sentinel AFTERWARDS) then
  #    reported the build as failed. finalize_ast already gets this right for
  #    its own IO check — "Empty-source is a QUALITY failure, not a broken AST"
  #    — and this is the same class of pass, so it degrades the same way.
  #
  # 2. NOT ROUTED THROUGH TargetedEdit, deliberately. It looks like the right
  #    tool — smoke findings are node-local and the validator loop already
  #    tries a splice before a full fix_code — but it cannot take this work:
  #    attempt_fix/2 only accepts errors matching "Component 'X' is missing the
  #    required property: 'Y'" (fixable_errors/1) and its safety contract puts
  #    bindings and data wiring explicitly out of reach. A smoke finding is
  #    neither a missing prop nor a copy fill: a blank hero wants a REBIND or a
  #    GATE, which is exactly what that module is built not to touch. Wiring it
  #    in would escalate 100% of the time and read like an optimisation that
  #    isn't there. Making smoke findings cheap needs a deterministic repair
  #    step (gate the node) in AstRepair, not a splice — that is its own change.
  defp smoke_fix(current_json, issues) do
    candidate = AI.fix_code(current_json, format_smoke_issues(issues))

    if usable_repair?(candidate), do: {:ok, candidate}, else: :keep
  end

  # A repair is usable only if it is a real document. A failure placeholder or
  # undecodable JSON means the fix did not happen — not that the app is broken.
  defp usable_repair?(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{"__build_failed__" => true}} -> false
      {:ok, map} when is_map(map) and map_size(map) > 0 -> true
      _ -> false
    end
  end

  defp usable_repair?(_), do: false

  # Turn SmokeCheck findings into a fix_code instruction. These are POST-LOAD
  # problems (the app rendered, but a section is empty/blank/broken), so the
  # guidance steers toward content/binding fixes, not structural rewrites.
  defp format_smoke_issues(issues) do
    body = issues |> Enum.map(fn i -> "  - #{i["detail"]}" end) |> Enum.join("\n")

    """
    The generated app is structurally valid but has these problems once its data
    loads. Fix the ROOT CAUSE in the AST — do NOT remove features or restyle:
    #{body}

    Likely fixes: a primary list/chart that loads EMPTY needs realistic seed rows
    in "state" (or a corrected data_source binding); a blank hero needs its
    "content" bound to a real value (or literal text); a missing $state root is a
    typo or a forgotten state key / fetch target — add or correct it. Output the
    COMPLETE corrected app as one ```json block.
    """
  end

  def mark_failed(build, user_id) do
    {:ok, _} = Sandbox.update_build(build, %{raw_code: "bad_code"})
    Sandbox.list_builds(user_id)
  end

  @doc """
  UX-AUDIT-8 M2 – TELL THE HOST EVEN IF THEY PUT THE DEVICE DOWN.

  Generation takes anywhere from a few seconds to a few minutes, and putting
  the device down while it runs is the ordinary thing to do. The failure was a
  PubSub broadcast that only a connected socket turned into anything, so the
  more likely path – slow builds fail more often than fast ones – was the one
  where nothing was ever said.

  Sent from the JOB rather than from the channel's `handle_info`, which is the
  whole point: that clause only runs in a socket that is still there, and the
  person who needs this is the one who is not. It is not a second carrier for
  the snackbar – the snackbar now waits for an open the host is present for
  (`_pruneFailedBuilds`), and this is what tells them there is an open worth
  making.

  Legitimate, rare and self-addressed: about a thing the host asked for by
  name, reaching nobody but them, and impossible to produce on a schedule.
  `HostNotify` never mutes a host, so it arrives whatever else they turned off.
  """
  def notify_generation_failed(build, message) do
    Autogenesis.HostNotify.user(build.owner_id, build, message, %{
      "kind" => "build_failed",
      "build_id" => build.id,
      "retryable" => retryable?(Sandbox.get_build(build.id))
    })
  rescue
    e -> Logger.warning("Builds: failure notice for build #{build.id} failed: #{Exception.message(e)}")
  end

  # ====================================================================
  # EVOLUTION
  # ====================================================================

  def evolve(
        active_build,
        prompt,
        user_context \\ %{},
        attachments \\ [],
        recent \\ [],
        edit_meta \\ %{}
      ) do
    # Same bounded `:builds` queue as generation (backpressure + retries + crash
    # visibility). Pass the build id; the worker reloads the row.
    %{
      "kind" => "evolve",
      "build_id" => active_build.id,
      "prompt" => prompt,
      "user_context" => user_context,
      "attachments" => attachments,
      # AUDIENCE SCOPE (Phase 2): which surface this evolve addresses. The
      # generator sees ONLY that surface's tree; the worker splices the result
      # back. Editing a LINKED surface normalizes to "internal" (one evolve
      # updates all linked — that is what linked means).
      "audience" => Map.get(edit_meta, :audience) || "internal",
      # Edit Mode rolling context (last <=10 prior instructions this session).
      "recent" => recent,
      # Suggestion-origin telemetry (did this start from a tapped chip).
      "from_suggestion" => Map.get(edit_meta, :from_suggestion, false),
      "suggestion_text" => Map.get(edit_meta, :suggestion_text),
      # NODE-PINNED QUICK EDIT: the nid of the component the owner
      # long-pressed, when this evolve came from the inline quick-edit flow.
      # Routes the request to the targeted prop-splice lane pinned to that
      # node's subtree (escalates to a full evolve if it needs more).
      "target_nid" => Map.get(edit_meta, :target_nid),
      # DRAFT SESSION: the result lands in Builds.Draft (owner-only view)
      # instead of raw_code + a version — published on explicit publish.
      "draft" => Map.get(edit_meta, :draft, false),
      # MANAGER-PLAN §3: "manager" marks an add the manager proposed (tapped
      # or automatic); it takes the careful backend and, when automatic,
      # tells the hosts with an Undo when it lands.
      "source" => Map.get(edit_meta, :source),
      "auto" => Map.get(edit_meta, :auto, false),
      "card" => Map.get(edit_meta, :card),
      # An accepted suggestion too big for the quick lane (AdditionRunner's
      # escalate): %{"id", "label", "card"}, so its landing gets the same
      # "Added … · Undo" as a quick one.
      "addition" => Map.get(edit_meta, :addition),
      # TIME-SHAPE-PLAN §1: a page rebuild for a shape change STAGED in the
      # draft. The row still has the old shape until Publish, so the edit
      # model is told the new one ([lifecycle, param]), and the landing marks
      # the draft so Publish does not rebuild the page a second time.
      "lifecycle" => Map.get(edit_meta, :lifecycle),
      "shape_rebuild" => Map.get(edit_meta, :shape_rebuild, false),
      # AI-DOOR-PLAN: the phase tab this edit came from (nil = whole page).
      "phase_tab" => Map.get(edit_meta, :phase_tab),
      # WALK-LOG journey 7: an idea that changes what is there – the cheap
      # rungs first, then the full rewrite (AI.evolve_code's `change_only`).
      "change_only" => Map.get(edit_meta, :change_only, false),
      # AI-DOOR audit (Sep 29 2026): the HOST who asked – the owner or a
      # co-host – and the ask's token. How it went reaches the one who asked,
      # and the reply's Undo undoes exactly this landing.
      "actor_id" => Map.get(edit_meta, :actor_id),
      "ask" => Map.get(edit_meta, :ask)
    }
    |> Autogenesis.Workers.BuildRunner.new()
    |> Oban.insert()

    :ok
  end

  @doc false
  # Body of an evolution job (was the evolve Task). Reloads the build, runs the
  # LLM evolve pipeline, broadcasts. Same attempt-aware retry handling.
  def run_evolution(%{"build_id" => build_id, "prompt" => prompt} = args, attempt, max_attempts) do
    user_context = Map.get(args, "user_context") || %{}
    attachments = Map.get(args, "attachments") || []
    recent = Map.get(args, "recent") || []
    from_suggestion = Map.get(args, "from_suggestion") || false
    suggestion_text = Map.get(args, "suggestion_text")
    build = Sandbox.get_build!(build_id)
    owner_id = build.owner_id
    # AI-DOOR audit (Sep 29 2026): the host who asked – the owner, or a
    # co-host ("owners invite for a reason"). Their app is the one waiting,
    # so how it went goes to them; the platform's own asks have no asker.
    actor_id = Map.get(args, "actor_id") || owner_id
    library_actor = if is_nil(args["source"]) && Sandbox.host?(build, args["actor_id"]), do: args["actor_id"]
    ask = Map.get(args, "ask")

    # MANAGER-PLAN §3: a manager add runs on the careful model (see
    # AI.put_backend_override/1) — nobody is waiting, and the page is live.
    manager? = Map.get(args, "source") == "manager"
    if manager?, do: AI.put_backend_override(manager_backend())
    # Set by AI.evolve_code only when this run's intake read a fact change –
    # or, since the AI-DOOR audit, artwork or the desk's part.
    Process.delete(:gen_fact_change)
    Process.delete(:gen_side_asks)
    Process.delete(:gen_side_adds)
    Process.delete(:gen_side_busy)
    Process.delete(:gen_side_look)
    Process.delete(:evolve_rebased)
    Process.put(:ask_reply, %{"lines" => []})
    # A host's own ask puts the new event's note away – its reply replaces it.
    if is_binary(ask) and ask != "", do: clear_build_note(build_id)

    # DRAFT SESSION: this evolve belongs to an open edit session. Successive
    # draft edits compound on the STAGED ast (not raw_code), and the result is
    # staged + pushed to owner sockets only — nothing publishes until the owner
    # confirms. The flag from the job args is authoritative for ROUTING (a
    # draft-session evolve must never publish live, even if the session was
    # discarded while this job was queued/running — the completion branch
    # re-checks and drops the orphaned result instead).
    draft? = Map.get(args, "draft") == true
    draft = if draft?, do: Autogenesis.Builds.Draft.get(build_id)
    base_code = Autogenesis.Builds.Draft.ast_json(draft) || build.raw_code
    draft_overrides = if draft, do: Map.get(draft, "state_overrides") || %{}, else: %{}

    # AUDIENCE SCOPE (Phase 2): extract the surface this evolve addresses —
    # the generator sees ONLY that tree (plus a one-line audience note), and
    # the result is spliced back into the full document below. A linked (or
    # unknown) audience normalizes to "internal" = the base tree, which for a
    # fork-less build is byte-equivalent to the whole document.
    audience = Map.get(args, "audience") || "internal"

    {audience, surface_code} =
      Autogenesis.Audiences.edit_surface_json(base_code, audience)

    # Signal the START of the evolve so the client shows an "updating…" timer —
    # essential for SERVER-initiated evolves, which the
    # client never marked itself. User-initiated evolves already marked locally;
    # the client ignores this if it's already tracking the build (but always
    # adopts the PHASE — "generating" here — so the progress UX is honest about
    # what stage the pipeline is in; see run_draft_publish's "publishing").
    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "user_builds_#{actor_id}",
      {:build_updating, build_id, %{phase: "generating", audience: audience}}
    )

    # AI-DOOR audit: what the draft's PAGE was when this ask read it. A small
    # lane's answer lands only on that page; if the host edited it by hand
    # meanwhile, the lane runs again on the page as it is (`rebase_small/4`).
    base_sig = if draft?, do: Autogenesis.Builds.Draft.page_sig(draft)

    # A WHOLE-PAGE REWRITE LOCKS THE PAGE (owner, Sep 29 2026: "for a full
    # generation, lets just lock manual edits"). The full lane calls this as
    # it starts: inside the add queue's landing lock – so no add lands between
    # the mark and the read – the draft is marked, every editor's app greys
    # its hand edits, and the rewrite gets the draft as it is NOW.
    on_rewrite =
      if draft? do
        fn ->
          Autogenesis.Workers.AdditionRunner.with_landing_lock(build_id, fn ->
            Autogenesis.Builds.Draft.mark_rewriting(build_id, actor_id)
            Process.put(:evolve_rewriting, true)
            Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build_id}", {:draft_rewriting, build_id, true})

            fresh = Autogenesis.Builds.Draft.get(build_id)
            fresh_base = Autogenesis.Builds.Draft.ast_json(fresh) || base_code
            Process.put(:evolve_rebased, fresh_base)
            {_aud, fresh_surface} = Autogenesis.Audiences.edit_surface_json(fresh_base, audience)
            AI.maybe_lower_for_evolve(fresh_surface, build_id, (fresh && Map.get(fresh, "state_overrides")) || %{})
          end)
        end
      end

    try do
      processed = process_attachments(attachments)

      # EMPTY CANVAS: nothing of the user's exists on this surface yet. Safe to
      # generate from nothing, because there is nothing to lose. This is an
      # AST-SHAPE test, not an intent test — on an empty surface it does not
      # matter how the request is phrased; a first-time surface generation is
      # the only sensible answer either way.
      empty_canvas? =
        reset_canvas_ast?(surface_code) or blank_reference_ast?(surface_code)

      # WHY THERE IS NO LONGER A "start over" REGEX HERE.
      #
      # fresh_rebuild_request?/1 used to classify INTENT from the prompt, and
      # a match on a POPULATED tree routed to AI.build_app — which generates
      # from nothing and passes no state, orphaning every row behind the old
      # tree. That was the P0 bug.
      #
      # The first fix narrowed it. The right fix is to delete it: classifying
      # "does this person want a redesign" is intake's job, it runs on every
      # evolve already, and it is measurably better at it. The regex required
      # the literal words page/app/screen, so it missed "redo this whole
      # thing" and "redo this whole page" — both of which intake classified as
      # rehaul correctly. A regex cannot be made good at this; it can only be
      # made longer.
      #
      # So: shape decides whether there is anything to preserve (here), and
      # intake decides what the person wants (edit_scope "rehaul", read in
      # AI.evolve_code). When intake fails open, the request degrades to an
      # ordinary evolve — a more conservative edit than asked for, which is
      # the safe direction to fail.
      #
      # reset_canvas_request?/1 STAYS. That one is not a classification, it is
      # an explicit destructive command ("wipe this page and start over"),
      # it runs before any LLM spend, and its two-regexes-must-both-match bar
      # is deliberately hard to trip. Conservatism is the whole point of it.
      fresh_surface? = not reset_canvas_request?(prompt) and empty_canvas?

      new_json =
        cond do
          reset_canvas_request?(prompt) ->
            reset_canvas_ast(build)

          fresh_surface? ->
            AI.build_app(prompt, build_id, user_context, processed,
              owner_id: build.owner_id,
              library_actor_id: library_actor,
              library_request: prompt,
              # Rebuilding a forked surface keeps that surface's framing.
              audience: audience,
              # A rebuilt surface keeps the build's declared topology; the
              # interactive clarification flow is generation-path only.
              subject_model: build.subject_model
            )

          true ->
            AI.evolve_code(
              AI.maybe_lower_for_evolve(surface_code, build_id, draft_overrides),
              prompt,
              "dummy_module",
              user_context,
              processed,
              build_id,
              owner_id: build.owner_id,
              library_actor_id: library_actor,
              library_request: prompt,
              # A saved section installed on one audience still shares the event's
              # collection storage with the other audience. Read both on replay.
              library_document: fn ->
                current_draft = if draft?, do: Autogenesis.Builds.Draft.get(build_id)
                Autogenesis.Builds.Draft.ast_json(current_draft) || Sandbox.get_build!(build_id).raw_code
              end,
              recent: recent,
              from_suggestion: from_suggestion,
              suggestion_text: suggestion_text,
              audience: audience,
              # The declared topology rides every evolve prompt so the edit
              # model never re-guesses it from the tree.
              subject_model: build.subject_model,
              # Node-pinned quick edit (nil for ordinary evolves).
              target_nid: Map.get(args, "target_nid"),
              # Rehaul is decided by intake now (edit_scope "rehaul"), read
              # inside evolve_code. Nothing upstream needs to guess it.
              #
              # TIME-SHAPE-PLAN §1: read platform-fact changes out of the
              # owner's words ("move it to the 12th") so they go the fact
              # route instead of becoming page text. Never for the platform's
              # own rebuild or the manager's adds, and not for a node-pinned
              # tweak (a text change on one block, where intake does not run).
              # AI-DOOR audit: a pinned ask reads facts too – "move it to
              # Saturday" said while pointing at a block is still a date.
              detect_facts: Autogenesis.EditFacts.detect?(Map.get(args, "source")),
              event_facts: Autogenesis.EditFacts.facts_note(build),
              today: Date.to_iso8601(Autogenesis.FactChange.owner_today(build)),
              # A staged shape change's rebuild: the NEW shape, not the row's.
              lifecycle: Map.get(args, "lifecycle"),
              # AI-DOOR-PLAN: which phase the host was looking at.
              phase_tab: Map.get(args, "phase_tab"),
              # WALK-LOG journey 7: cheap rungs before the full rewrite.
              change_only: Map.get(args, "change_only") == true,
              # AI-DOOR-PLAN step 5: may one sentence become several small
              # adds? Only the host's own words (no platform/manager source,
              # not a node-pinned tweak).
              fan_out: Map.get(args, "source") in [nil, ""],
              # AI-DOOR audit: the look lane's inputs (the asking host's
              # saved looks, the owner's brand colours), the words lane's
              # language, and the full lane's lock-and-rebase hook.
              looks: saved_looks_of(actor_id),
              brand: brand_colours_of(owner_id),
              language: build.language,
              on_rewrite: on_rewrite
            )
        end

      # AI-DOOR audit: a small lane's answer, landed on the page as it is now.
      new_json = if draft?, do: rebase_small(new_json, build_id, base_sig, audience), else: new_json
      # Whatever the answer was built on – the draft at the start, or the one
      # the rewrite or the rebase re-read – is what it is spliced into.
      base_code = Process.get(:evolve_rebased) || base_code

      # INTAKE DECLINE (evolve_code or the rebuild-path build_app): nothing
      # was generated and the existing app stays exactly as-is — surface the
      # friendly reason through the normal evolution_failed push and stop.
      outcome =
      case new_json do
        {:declined, reason} ->
          ask_reply_put("status", "declined")
          ask_reply_line(reason)

          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "user_builds_#{actor_id}",
            {:evolution_failed, "bad_code", reason, build}
          )

          :ok

        # AI-DOOR audit: THE LOOK LANE answered with theme tokens or a saved
        # look. It lands through the hand door's own theme write, on the
        # draft as it is now – one undo step, staged like any look.
        {:look, change, summary} ->
          case land_look(build, change, actor_id, ask) do
            :ok ->
              ask_reply_line(summary)
              ask_reply_put("undo", true)

            {:error, msg} ->
              ask_reply_put("status", "failed")
              ask_reply_line(msg)
          end

          Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_builds_#{actor_id}", {:draft_evolution_persisted, build_id})
          :ok

        # THE WORDS LANE found nothing to change (Sep 30 2026): the page
        # stays as it is, the reply says why, and there is nothing to undo.
        # Or a lane asked WHICH ONE the host meant. "unchanged" rides the
        # funnel's `ask_answered` with the rung that said it.
        {:unchanged, summary} ->
          ask_reply_put("status", "unchanged")
          ask_reply_line(summary)
          Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_builds_#{actor_id}", {:draft_evolution_persisted, build_id})
          :ok

        # TIME-SHAPE-PLAN §1: the request only changed platform facts
        # ("make it $15"). No page generation ran — the facts go their own
        # route below — so clear the owner's "evolving…" state exactly the way
        # a finished draft evolve does (evolution_complete with the build).
        :facts_only ->
          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "user_builds_#{actor_id}",
            {:draft_evolution_persisted, build_id}
          )

          :ok

        # AI-DOOR-PLAN step 5: one sentence, several independent additions.
        # Each goes on the add queue as its own small add, in the phase the
        # host was on, and lands (in the draft, when there is one) as it is
        # ready. The spinner clears now – the adds show their own progress.
        # One sentence is one edit: the quota was spent once, by the channel.
        {:fan_out, additions} ->
          started = Autogenesis.Workers.AdditionRunner.start_requests(build, additions, actor_id, phase_tab: Map.get(args, "phase_tab"))
          # The reply names what is being added; each add shows its own
          # progress and lands when it is ready.
          if started > 0,
            do: ask_reply_line(adding_line(additions)),
            else: ask_reply_line(busy_line(additions))

          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "user_builds_#{actor_id}",
            {:draft_evolution_persisted, build_id}
          )

          :ok

        new_json when is_binary(new_json) ->
          # TOPOLOGY RE-DECLARATION: evolve intake confidently reported that
          # this edit changes who uses the app ("let my friends join from
          # their phones"). Persist it, or the stale stored value fights every
          # later evolve prompt.
          persist_subject_model_change(build_id)

          # COMPONENT-CONTRACT-PLAN §3b: a vote Mimi added, from the edit box
          # or Ask Mimi (`vote_added`, door "mimi").
          Autogenesis.Poll.track_added(build_id, actor_id, base_code, new_json, "mimi")
          # §9: a platform part's look or slots, changed by Mimi.
          Autogenesis.PartLooks.track_changes(build_id, actor_id, base_code, new_json, "mimi")

          # A block Mimi sent to the other page, moved or copied (Sep 30 2026).
          for sent <- Autogenesis.StructuralEdit.sent_to_pages() do
            Autogenesis.Funnel.track("block_page_sent", %{user_id: actor_id, build_id: build_id, props: Map.put(sent, "door", "mimi")})
          end

          # Splice the evolved SURFACE back into the full document: an internal
          # evolve carries the forks over untouched; a fork evolve never touches
          # the internal tree. A no-op for fork-less builds.
          new_json = Autogenesis.Audiences.splice_json(base_code, audience, new_json)

          # COMPONENT-CONTRACT-PLAN §2 — WHICH PAGE AN AI ADD WENT TO. Each
          # page is its own screen and the model writes the block onto one
          # (the tab note tells it which the host is looking at), so there is
          # nothing to place – only to report, for the reply ("added to
          # Memories") and the funnel. Only when the host asked from a page
          # tab (the line answers "where did it go?" for the page they were
          # looking at), and not for a page built from nothing, a wiped canvas
          # or a redesign, where every block is new.
          added =
            if fresh_surface? or reset_canvas_request?(prompt) or Process.get(:gen_rung) == "rehaul" or
                 Autogenesis.EventPages.tab(args["phase_tab"]) == nil,
               do: %{},
               else: Autogenesis.EventPages.added_to(base_code, new_json)

          placed_in =
            case Enum.max_by(added, &elem(&1, 1), fn -> nil end) do
              {page, n} ->
                Autogenesis.Funnel.track("ai_add_placed", %{
                  user_id: actor_id,
                  build_id: build_id,
                  props: %{"page" => page, "tab" => args["phase_tab"], "count" => n, "rung" => Process.get(:gen_rung) || "full"}
                })

                %{"phase" => page, "count" => n}

              nil ->
                nil
            end

          new_json = inject_location_into_json(new_json, user_context)
          new_json = Autogenesis.MediaSeeds.resolve_json(new_json)
          seed_csv_collections(build_id, processed)
          record_attachment_manifest(build_id, attachments)

          # Persist ONCE in the job (see run_generation). The build-channel
          # broadcast (collaborators' open apps) also moves here — it used to fire
          # once per owner socket too.
          msg =
            case finalize_evolution(new_json, prompt, build) do
              {:evolution_complete, final_json, _p, b} when draft? ->
                # STAGE, don't ship — unless the session ended (discard) while this
                # evolve was in flight, in which case the result has no home: drop
                # it rather than resurrect a discarded draft or publish it live
                # behind the owner's back.
                if Autogenesis.Builds.Draft.active?(b.id) do
                  # The lower pass above already folded the session's inline _c
                  # edits into the new AST's fresh seeds, so drop those staged
                  # overrides (the draft twin of clear_hoisted_state — a stale
                  # _cN must not shadow them).
                  # prune_content_overrides rides the same write: the lower pass
                  # folded the session's inline _c edits into the new AST's fresh
                  # seeds, and this is one step in the undo stack, one row write.
                  Autogenesis.Builds.Draft.put_ast(b.id, final_json, "evolve",
                    # AI-DOOR audit: the reply's Undo undoes exactly this.
                    ask: ask,
                    prune_content_overrides: true,
                    # The host's own words the words lane rewrote, staged as
                    # their inline edit is (WordsEdit.host_words/2).
                    overrides: Process.get(:gen_word_overrides) || %{},
                    # SURFACE-AWARE PUBLISH: record which audience this evolve
                    # touched so run_draft_publish can clear that surface's
                    # stale _c* seeds and mount/smoke the right surface.
                    audience: audience,
                    # TIME-SHAPE-PLAN §1: the page now follows the staged
                    # shape, so Publish must not rebuild it again.
                    facts_page: Map.get(args, "shape_rebuild") == true
                  )

                  # Session prompt log — makes the eventual publish's version
                  # row carry the owner's actual words (see Draft.publish_prompt).
                  Autogenesis.Builds.Draft.append_prompt(b.id, prompt)

                  # A targeted (prop-splice) evolve produces no fresh chips —
                  # keep the existing ones instead of overwriting with [].
                  unless Process.get(:gen_targeted, false),
                    do: persist_suggestions(b.id, Process.get(:gen_suggestions) || [])

                  result = %{
                    build: b,
                    ast: decode_ast(final_json),
                    changes: Process.get(:gen_changes),
                    # AI-DOOR-PLAN: "Added to After the event" on the reply.
                    placed: placed_in
                  }

                  # Owner sockets only — the build channel filters on owner?.
                  Phoenix.PubSub.broadcast(
                    Autogenesis.PubSub,
                    "build_#{b.id}",
                    {:draft_evolved, result}
                  )

                  ask_reply_page(Process.get(:gen_changes), placed_in)
                  ask_reply_put("undo", true)
                  track_build_note(b.id, actor_id, false)
                end

                # Clears the owner's "evolving…" spinner without a launcher refresh.
                {:draft_evolution_persisted, b.id}

              {:evolution_complete, final_json, p, b} ->
                # Clear stale _c* seeds on the row of the surface this evolve
                # targeted (linked audiences resolve to "internal") BEFORE the
                # persist/mount: load_state merges seeds UNDER stored state, so
                # a stale stored _cN would shadow the new AST's fresh seed and
                # ride the build_updated broadcast as wrong text. The user's
                # inline edits are safe — the lower pass already folded them
                # into final_json's seeds.
                clear_hoisted_state(
                  b.id,
                  Autogenesis.Audiences.state_namespace(decode_ast(final_json), audience)
                )

                result = persist_evolution(b, final_json, p, owner_id, audience: audience)

                # The host's own words the words lane rewrote go live the way
                # their inline edit does, on an event with no draft open.
                write_host_words(b.id, Process.get(:gen_word_overrides))

                # Rules referencing things this evolution renamed/removed get
                # repaired (jaro) or paused with a fix-it notification — never
                # left firing into the void. Best-effort; never raises.
                Autogenesis.Notifications.revalidate_rules_for_build(b.id)

                # A targeted (prop-splice) evolve produces no fresh chips —
                # keep the existing ones instead of overwriting with [].
                unless Process.get(:gen_targeted, false),
                  do: persist_suggestions(b.id, Process.get(:gen_suggestions) || [])
                # Plain-language "what changed" for the client's change bubbles
                # (ephemeral — rides the broadcast, not persisted). nil = show nothing.
                result = Map.put(result, :changes, Process.get(:gen_changes))
                result = Map.put(result, :placed, placed_in)

                # FRESH-SURFACE PARITY: a first-time surface generation is a
                # fresh build in spirit — record its prompt on the builds row
                # exactly like create_build does for normal apps, so
                # builds.prompt/raw_code read the same way in both flows.
                # (raw_code was already updated by persist_evolution's mount.)
                if fresh_surface? do
                  case Sandbox.update_build(Sandbox.get_build!(b.id), %{prompt: prompt}) do
                    {:ok, _} -> :ok
                    other -> Logger.warning("fresh-surface prompt update failed: #{inspect(other)}")
                  end
                end

                Phoenix.PubSub.broadcast(
                  Autogenesis.PubSub,
                  "build_#{b.id}",
                  {:build_evolved, result}
                )

                # MANAGER-PLAN §3: the manager's add landed — log it with an
                # Undo (the previous version) and, when automatic, tell the
                # hosts. A tapped add is logged too so "What Mimi did" is
                # complete, without the push (the owner watched it land).
                if manager?, do: note_manager_add(b, args)

                # An accepted suggestion the quick lane handed over: the same
                # landing notice, with an Undo, as a quick one.
                if is_map(Map.get(args, "addition")),
                  do: Autogenesis.Workers.AdditionRunner.landed_by_evolve(b, args["addition"])

                {:evolution_persisted, result}

              other ->
                other
            end

          if match?({:evolution_failed, _, _, _}, msg) do
            ask_reply_put("status", "failed")
            ask_reply_line(elem(msg, 2))
          end

          Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_builds_#{actor_id}", msg)
          :ok
      end

      # TIME-SHAPE-PLAN §1: the fact half of the request, routed AFTER the
      # page half has landed (so a staged shape's rebuild compounds on the
      # page edit rather than racing it). An edit-mode evolve whose session
      # was discarded while it ran has no draft to stage into — the fact is
      # dropped with the rest of it, never turned into a card behind the
      # owner's back.
      case Process.get(:gen_fact_change) do
        raw when is_map(raw) and map_size(raw) > 0 ->
          if not draft? or Autogenesis.Builds.Draft.active?(build_id) do
            # AI-DOOR audit: the name writes now (as by hand), who can get in
            # is the hand door's own card, the shape stays the owner's – then
            # the rest is staged as before.
            {rest, notes} = Autogenesis.EditFacts.apply_live(Sandbox.get_build!(build_id), raw, actor_id)
            Enum.each(notes, &ask_reply_line/1)

            if rest != %{} do
              Sandbox.get_build!(build_id)
              |> Autogenesis.EditFacts.handle(rest, draft: draft?)
              |> ask_reply_facts()
            end
          end

        _ ->
          :ok
      end

      # AI-DOOR audit: what was not the page at all. New artwork goes through
      # the artwork sheet's own door (the five, the quota); the desk's part –
      # people, messages, settings, questions – is handed back to the app,
      # which offers it to the desk's Ask Mimi in one tap.
      case Process.get(:gen_side_asks) do
        %{} = side ->
          with art when is_binary(art) <- side["artwork"] do
            case AutogenesisWeb.BuildChannel.Hosting.request_motif(Sandbox.get_build!(build_id), actor_id, art) do
              :ok -> ask_reply_line("New artwork is on its way – it waits in your edits.")
              {:error, _code, msg} -> ask_reply_line(msg)
            end
          end

          with desk when is_binary(desk) <- side["elsewhere"], do: ask_reply_put("desk", desk)

        _ ->
          :ok
      end

      # A NEW LOOK BESIDE A SMALL CHANGE (stress set 5, Sep 30 2026): "rename
      # the menu to On the table and make it feel like a harvest festival"
      # went to the whole-page rewrite – two small lanes in one sentence had
      # no road but the big one. The change took its own lane above; the look
      # lands now, on the draft as it is, under the same ask, so the reply's
      # one Undo takes back both (`Draft.undo_ask/2`).
      case Process.delete(:gen_side_look) do
        look when is_binary(look) ->
          if (Process.get(:ask_reply) || %{})["status"] not in ["declined", "failed"],
            do: side_look(build, look, actor_id, ask)

        _ ->
          :ok
      end

      # THE CHANGE AND THE ADDS (stress pass, Sep 30 2026): "remove the
      # countdown and add a playlist section" went to the whole-page rewrite
      # ($0.83, 52 s, the page locked) because it mixed a change with an add.
      # Now the change took its own small lane above and the additions intake
      # listed beside it go on the add queue, each landing when it's ready –
      # the same queue a purely-adding ask fans out to.
      case Process.delete(:gen_side_adds) do
        [_ | _] = adds ->
          if (Process.get(:ask_reply) || %{})["status"] not in ["declined", "failed"] do
            started = Autogenesis.Workers.AdditionRunner.start_requests(build, adds, actor_id, phase_tab: Map.get(args, "phase_tab"))

            if started > 0,
              do: ask_reply_line(adding_line(adds)),
              else: ask_reply_line(busy_line(adds))
          end

        _ ->
          :ok
      end

      # The add queue was full: the change landed, the adds are SAID, never
      # dropped without a word (stress set 4, Sep 30 2026).
      case Process.delete(:gen_side_busy) do
        [_ | _] = adds -> ask_reply_line(busy_line(adds))
        _ -> :ok
      end

      send_ask_reply(build_id, actor_id, ask, args)
      outcome
    rescue
      e ->
        # A retry re-raises inside the handler and never comes back here; only
        # a crash that is final reaches the lines below.
        result = handle_build_crash(:evolve, build, actor_id, e, attempt, max_attempts, __STACKTRACE__)
        # AI-DOOR audit (Sep 30 2026): the crash reaches the ask's reply too –
        # inside an event it was only ever a log line, so the host saw the
        # spinner stop and nothing else.
        ask_reply_put("status", "failed")
        ask_reply_line("Something went wrong making that change – try again.")
        send_ask_reply(build_id, actor_id, ask, args)
        result
    after
      # The page is the host's again, whatever happened.
      if Process.delete(:evolve_rewriting) do
        Autogenesis.Builds.Draft.clear_rewriting(build_id)
        Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build_id}", {:draft_rewriting, build_id, false})
      end
    end
  end

  # ── AI-DOOR audit (Sep 29 2026): the ask's reply, and its landings ─────────

  # A small lane's answer was worked out on the draft as it stood when the
  # ask began. The host may have edited the page by hand since: then the same
  # rung runs again on the page as it is now (`AI.replay_small/5`, stashed by
  # the ladder – a patch intake wrote re-applies with no model call), and
  # what lands never undoes their edit. A rung that cannot re-apply says so
  # rather than landing a stale tree. A full rewrite never gets here moved:
  # the page was locked while it ran.
  defp rebase_small(new_json, build_id, base_sig, audience) when is_binary(new_json) do
    replay = Process.get(:gen_replay)
    current = Autogenesis.Builds.Draft.get(build_id)

    cond do
      not is_function(replay, 1) or is_nil(current) or Process.get(:evolve_rewriting) == true ->
        new_json

      Autogenesis.Builds.Draft.page_sig(current) == base_sig ->
        new_json

      true ->
        fresh_base = Autogenesis.Builds.Draft.ast_json(current) || Sandbox.get_build!(build_id).raw_code
        {_aud, surface} = Autogenesis.Audiences.edit_surface_json(fresh_base, audience)
        lowered = AI.maybe_lower_for_evolve(surface, build_id, Map.get(current, "state_overrides") || %{})

        case replay.(lowered) do
          {:ok, json, summary} ->
            Process.put(:evolve_rebased, fresh_base)
            Process.put(:gen_changes, %{"added" => [], "changed" => [summary], "removed" => []})
            Autogenesis.Funnel.track("ask_rebased", %{build_id: build_id, props: %{"rung" => Process.get(:gen_rung), "ok" => true}})
            json

          _ ->
            Autogenesis.Funnel.track("ask_rebased", %{build_id: build_id, props: %{"rung" => Process.get(:gen_rung), "ok" => false}})
            {:declined, "The event changed while Mimi was working on it – ask again."}
        end
    end
  end

  defp rebase_small(other, _build_id, _base_sig, _audience), do: other

  defp land_look(build, %{"look_id" => id}, actor_id, ask) when is_integer(id) do
    case Autogenesis.SavedLooks.get_owned(actor_id, id) do
      %{theme: theme} when is_map(theme) -> stage_look(build, theme, actor_id, %{"look_id" => id, "ask" => ask, "door" => "ask"})
      _ -> {:error, "That look isn't saved any more."}
    end
  end

  defp land_look(build, %{"theme" => theme}, actor_id, ask) when is_map(theme),
    do: stage_look(build, theme, actor_id, %{"ask" => ask, "door" => "ask"})

  defp land_look(_build, _change, _actor_id, _ask), do: {:error, "Couldn't change the look – try again."}

  # The look lane on the draft's theme as it is now – after the change it
  # rode beside has landed.
  defp side_look(build, look, actor_id, ask) do
    json = Autogenesis.Builds.Draft.ast_json(Autogenesis.Builds.Draft.get(build.id)) || Sandbox.get_build!(build.id).raw_code

    theme =
      case Jason.decode(json || "") do
        {:ok, %{"theme" => %{} = t}} -> t
        _ -> %{}
      end

    landed =
      with {:ok, change, summary} <- Autogenesis.LookEdit.attempt(theme, look, saved_looks_of(actor_id), brand_colours_of(build.owner_id)),
           :ok <- land_look(build, change, actor_id, ask) do
        ask_reply_line(summary)
        ask_reply_put("undo", true)
        true
      else
        {:error, msg} when is_binary(msg) ->
          ask_reply_line(msg)
          false

        _ ->
          ask_reply_line("The look didn't change – ask for it on its own.")
          false
      end

    Autogenesis.Funnel.track("ask_look_beside", %{user_id: actor_id, build_id: build.id, props: %{"ok" => landed}})
  rescue
    _ -> ask_reply_line("The look didn't change – ask for it on its own.")
  end

  defp stage_look(build, theme, actor_id, meta) do
    Autogenesis.Builds.Draft.start(build.id)

    case AutogenesisWeb.BuildChannel.Editing.stage_theme(Sandbox.get_build!(build.id), theme, actor_id, meta) do
      {:ok, _ast} ->
        Autogenesis.Funnel.track("look_applied", %{user_id: actor_id, build_id: build.id, props: %{"door" => "ask", "staged" => true, "saved" => Map.has_key?(meta, "look_id")}})
        :ok

      _ ->
        {:error, "Couldn't change the look – try again."}
    end
  end

  defp saved_looks_of(user_id) do
    user_id |> Autogenesis.SavedLooks.list() |> Enum.map(&%{id: &1.id, name: &1.name})
  rescue
    _ -> []
  end

  # The OWNER's brand: a co-host's own colours are not this event's.
  defp brand_colours_of(owner_id) do
    case Autogenesis.Accounts.get_user(owner_id) do
      nil -> []
      user -> Autogenesis.Brand.get(user)["colors"] || []
    end
  rescue
    _ -> []
  end

  defp ask_reply_put(key, value), do: Process.put(:ask_reply, Map.put(Process.get(:ask_reply) || %{}, key, value))

  defp ask_reply_line(line) when is_binary(line) and line != "" do
    reply = Process.get(:ask_reply) || %{}
    Process.put(:ask_reply, Map.put(reply, "lines", (reply["lines"] || []) ++ [String.slice(line, 0, 300)]))
  end

  defp ask_reply_line(_), do: :ok

  # What changed on the page – or, for an add, WHERE IT WENT (WALK-LOG
  # journey 7: the page's own bubble says the same, `placed_changes/2`).
  defp ask_reply_page(%{"note" => [_ | _] = note} = _changes, placed) do
    # THE NOTE (owner, Sep 30 2026) is the reply: the builder's own words.
    # "placed" still rides along, for the reply's jump to where it went.
    with %{"phase" => phase, "count" => n} when is_integer(n) and n > 0 <- placed,
         do: ask_reply_put("placed", phase)

    Enum.each(note, &ask_reply_line/1)
    desk_part()
  end

  # The builder's desk part becomes the reply's one-tap "Ask on the desk"
  # (AskDoors) – unless the edit intake already handed one over.
  defp desk_part do
    with d when is_binary(d) <- Process.get(:gen_desk),
         nil <- (Process.get(:ask_reply) || %{})["desk"],
         do: ask_reply_put("desk", d)
  end

  defp ask_reply_page(changes, placed) do
    model_lines =
      case changes do
        %{} = c -> Enum.filter(List.wrap(c["added"]) ++ List.wrap(c["changed"]) ++ List.wrap(c["removed"]), &is_binary/1)
        _ -> []
      end

    lines =
      with %{"phase" => phase, "count" => n} when is_integer(n) and n > 0 <- placed,
           label when is_binary(label) <- Autogenesis.EventPages.label(phase) do
        ask_reply_put("placed", phase)
        ["Added to #{label}"]
      else
        _ -> model_lines
      end

    # Four: one line per part when an ask held several (`AI.small_parts/3`).
    Enum.each(Enum.take(lines, 4), &ask_reply_line/1)
  end

  # A fact change's outcome, in the reply's words.
  defp ask_reply_facts({:staged, _facts, lines, _rebuilding}) when is_list(lines) do
    Enum.each(lines, fn
      %{"label" => l, "from" => f, "to" => t} -> ask_reply_line("#{l}: #{f} → #{t}")
      _ -> :ok
    end)

    ask_reply_put("facts_wait", true)
  end

  defp ask_reply_facts({:proposal, _change, _confirm}), do: ask_reply_line("Confirm the change on the card.")
  defp ask_reply_facts({:refused, msg}), do: ask_reply_line(msg)
  defp ask_reply_facts(:same), do: ask_reply_line("That's already how it is.")
  defp ask_reply_facts(_), do: :ok

  # The add queue's reply lines. One thing "appears", several "each appear";
  # a full queue names what to ask for again.
  defp adding_line([_] = adds), do: "Adding #{add_labels(adds)} – it appears when it's ready."
  defp adding_line(adds), do: "Adding #{add_labels(adds)} – each appears when it's ready."
  defp busy_line(adds), do: "Mimi is busy adding other things – ask for #{add_labels(adds)} again in a moment."
  defp add_labels(adds), do: adds |> Enum.map(&String.downcase(to_string(&1["label"]))) |> join_words()

  defp join_words([one]), do: one
  defp join_words([a, b]), do: "#{a} and #{b}"
  defp join_words(list) when is_list(list) and length(list) > 2, do: Enum.join(Enum.drop(list, -1), ", ") <> " and " <> List.last(list)
  defp join_words(_), do: "it"

  # ONE reply per ask, to the one who asked – whatever lanes it took. Only a
  # host's own ask from the Ask box carries a token; the platform's and the
  # manager's own evolves have no box to answer.
  defp send_ask_reply(build_id, actor_id, ask, args) do
    reply = Process.get(:ask_reply) || %{}

    if is_binary(ask) and ask != "" do
      payload =
        reply
        |> Map.put_new("status", "done")
        |> Map.put("ask", ask)
        |> Map.put("lines", Enum.uniq(reply["lines"] || []))

      Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build_id}", {:ask_reply, actor_id, payload})

      Autogenesis.Funnel.track("ask_answered", %{
        user_id: actor_id,
        build_id: build_id,
        props: %{
          "rung" => Process.get(:gen_rung) || "none",
          "status" => payload["status"],
          "patch_by" => Process.get(:gen_patch_by),
          "pinned" => Map.get(args, "target_nid") not in [nil, ""],
          "facts" => is_map(Process.get(:gen_fact_change)),
          "artwork" => is_map(Process.get(:gen_side_asks)) and Map.has_key?(Process.get(:gen_side_asks), "artwork"),
          "desk" => Map.has_key?(payload, "desk"),
          "rebased" => Process.get(:evolve_rebased) != nil and Process.get(:evolve_rewriting) != true,
          "cohost" => actor_id != nil and actor_id != Sandbox.get_build!(build_id).owner_id
        }
      })
    end

    Process.delete(:ask_reply)
    :ok
  rescue
    _ -> :ok
  end

  # THE HOST'S OWN WORDS, written live (WordsEdit.host_words/2): the inline
  # edit's own write – shared state, then every open page repainted.
  @doc false
  def write_host_words(build_id, %{} = words) when map_size(words) > 0 do
    case Autogenesis.Builds.StateServer.update(build_id, fn stored ->
           ns = Map.merge(stored, words)
           {ns, ns}
         end) do
      {:ok, ns} -> AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:app_state_changed, "internal", ns})
      _ -> :ok
    end
  rescue
    e -> Logger.warning("write_host_words failed for build #{build_id}: #{Exception.message(e)}")
  end

  def write_host_words(_build_id, _), do: :ok

  # A NEW EVENT'S NOTE (owner, Sep 30 2026): the builder's 1–3 lines to the
  # host, kept until they have read it. The owner's join hands it over as the
  # Ask box's reply (`build_note/1`); putting it away (`build_note_seen`) or
  # the next ask clears it. Best-effort, like the suggestions below.
  @doc false
  def put_build_note(build_id, lines, desk \\ nil)

  def put_build_note(build_id, [_ | _] = lines, desk) do
    note = if is_binary(desk) and desk != "", do: %{"lines" => lines, "desk" => desk}, else: %{"lines" => lines}
    Sandbox.Store.put_quiet(build_id, "build_note", note)
    :ok
  rescue
    _ -> :ok
  end

  def put_build_note(_build_id, _, _), do: :ok

  @doc """
  A new event's note to its host – `%{"lines" => [...], "desk" => words}`
  (the desk part only when there is one) – or nil once it has been read.
  """
  def build_note(build_id) do
    case Sandbox.Store.get_raw(build_id, "build_note", nil) do
      %{"lines" => [_ | _]} = note -> Map.take(note, ["lines", "desk"])
      _ -> nil
    end
  end

  def clear_build_note(build_id), do: Sandbox.Store.delete(build_id, "build_note")

  defp track_build_note(build_id, user_id, fresh?) do
    case Process.get(:gen_note) do
      [_ | _] = lines ->
        Autogenesis.Funnel.track("build_note_written", %{
          user_id: user_id,
          build_id: build_id,
          props: %{"lines" => length(lines), "fresh" => fresh?}
        })

      _ ->
        :ok
    end
  end

  # Best-effort: store the model's next-step suggestions on the build so the
  # client can render them as chips. NEVER raises — a suggestions write must
  # never fail a build (mirrors the telemetry safe_insert philosophy).
  def persist_suggestions(build_id, suggestions) when is_list(suggestions) do
    suggestions = drop_covered_suggestions(build_id, suggestions)

    Autogenesis.Repo.query!(
      "UPDATE builds SET suggestions = $1 WHERE id = $2",
      [suggestions, build_id]
    )

    :ok
  rescue
    e ->
      Logger.warning("persist_suggestions failed for build #{build_id}: #{Exception.message(e)}")
      :ok
  end

  def persist_suggestions(_, _), do: :ok

  # WALK-LOG journey 7: the model's chips offered "Add a photo gallery" on a
  # page that already takes photos. Checked against the page they will sit
  # over – the draft while one is open (every caller writes it first), the
  # saved page otherwise – by the same rule the join-time refresh uses.
  defp drop_covered_suggestions(build_id, suggestions) do
    build = Sandbox.get_build!(build_id)
    draft = Autogenesis.Builds.Draft.get(build_id)
    json = (Autogenesis.Builds.Draft.active?(build_id) && Autogenesis.Builds.Draft.ast_json(draft)) || build.raw_code

    ast =
      case is_binary(json) && Jason.decode(json) do
        {:ok, m} when is_map(m) -> m
        _ -> nil
      end

    Autogenesis.SuggestionCandidates.drop_covered(suggestions, ast, photo_drop: build.photo_drop)
  rescue
    _ -> suggestions
  end

  # Acceptance signal: the owner undid a change right after making it. Mark the
  # most recent evolve's generation_costs row reverted, with how long the change
  # survived before being undone. Best-effort; never raises.
  def mark_latest_evolve_reverted(build_id) do
    Autogenesis.Repo.query!(
      """
      UPDATE generation_costs
      SET reverted = true,
          reverted_within_ms =
            GREATEST(0, (EXTRACT(EPOCH FROM (now() - inserted_at)) * 1000)::bigint)
      WHERE id = (
        SELECT id FROM generation_costs
        WHERE build_id = $1 AND kind = 'evolve'
        ORDER BY inserted_at DESC
        LIMIT 1
      )
      AND reverted = false
      """,
      [build_id]
    )

    :ok
  rescue
    e ->
      Logger.warning(
        "mark_latest_evolve_reverted failed for build #{build_id}: #{Exception.message(e)}"
      )

      :ok
  end

  # The manager's evolve backend: Claude unless configured otherwise.
  defp manager_backend do
    case Application.get_env(:autogenesis, :manager_evolve_backend, :claude) do
      :cerebras -> :cerebras
      _ -> :claude
    end
  end

  defp note_manager_add(build, args) do
    versions = Sandbox.list_app_versions_for_build(build.id)
    # The version just written is the last; the one before it is the undo.
    undo_index = length(versions) - 2
    card = Map.get(args, "card")
    title =
      case card && Autogenesis.Shape.card(card) do
        %{title: t} -> String.downcase(t)
        _ -> "what the event needed"
      end

    summary = "Added #{title}"
    auto? = Map.get(args, "auto") == true

    Autogenesis.AutomationLog.record("manager_shape", %{
      build_id: build.id,
      user_id: build.owner_id,
      detail: %{
        "summary" => summary,
        "auto" => auto?,
        "undo" => if(undo_index >= 0, do: %{"version_index" => undo_index}, else: nil)
      }
    })

    if auto? do
      Autogenesis.HostNotify.hosts(build, "Mimi: #{summary} – open the event to see it, or undo it from the desk", %{
        "kind" => "manager_shaped",
        "open" => "desk"
      })
    end

    Sandbox.Store.put_quiet(build.id, "shape_day", %{"for" => Date.to_iso8601(Date.utc_today())})
    :ok
  rescue
    _ -> :ok
  end

  # After an evolve, the new AST carries fresh _cN content seeds (the user's edits
  # already folded in via lower -> LLM -> hoist). Drop the stale _c* keys from the
  # live state so the fresh seed wins on the next load. Gated + best-effort.
  #
  # SURFACE-AWARE (Phase 6r3): clear the row of the surface the evolve actually
  # targeted. A private evolve used to wipe the INTERNAL row's _c* (blanking My
  # Page text for every open client until a remount reseeded it) while the
  # private row kept its stale values — which then shadowed the evolve's fresh
  # seeds on the next mount.
  defp clear_hoisted_state(build_id, surface \\ "internal") do
    Autogenesis.Builds.StateServer.update_on(build_id, surface, fn stored ->
      cleaned =
        stored
        |> Enum.reject(fn {k, _} -> is_binary(k) and String.starts_with?(k, "_c") end)
        |> Map.new()

      {cleaned, cleaned}
    end)

    :ok
  rescue
    _ -> :ok
  end

  defp finalize_evolution(new_json, prompt, active_build) do
    case Jason.decode(new_json) do
      {:ok, %{"__build_failed__" => true}} ->
        {:evolution_failed, new_json,
         "This idea was too complex to build. Try simplifying your prompt.", active_build}

      {:ok, _ast} ->
        {:evolution_complete, new_json, prompt, active_build}

      {:error, _} ->
        fixed = AI.fix_code(new_json, "Invalid JSON format")

        case Jason.decode(fixed) do
          {:ok, _ast} ->
            {:evolution_complete, fixed, prompt, active_build}

          {:error, _} ->
            {:evolution_failed, fixed, "Something went wrong making that change – try again.", active_build}
        end
    end
  end

  defp reset_canvas_request?(prompt) when is_binary(prompt) do
    p = normalize_intent(prompt)

    Regex.match?(~r/\b(clear|wipe|empty|blank|reset)\b.*\b(page|app|screen|everything|all)\b/, p) and
      Regex.match?(
        ~r/\b(start over|from scratch|new build|new app|try again|blank slate|fresh)\b/,
        p
      )
  end

  defp reset_canvas_request?(_), do: false

  defp normalize_intent(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^\p{L}\p{N}\s']+/u, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp reset_canvas_ast(_build) do
    Jason.encode!(%{
      "__reset_canvas__" => true,
      "state" => %{},
      "actions" => %{},
      "ui" => %{
        "type" => "Container",
        "padding" => "loose",
        "children" => [
          %{
            "type" => "EmptyState",
            "icon" => "sparkles",
            "title" => "Ready for a fresh event",
            "subtitle" => "Tell Mimi what to build next."
          }
        ]
      }
    })
  end

  defp reset_canvas_ast?(raw_code) when is_binary(raw_code) do
    case Jason.decode(raw_code) do
      {:ok, %{"__reset_canvas__" => true}} -> true
      _ -> false
    end
  end

  defp reset_canvas_ast?(_), do: false

  defp blank_reference_ast?(raw_code) when is_binary(raw_code) do
    case Jason.decode(raw_code) do
      {:ok, %{} = ast} -> blank_reference_ast_map?(ast)
      _ -> false
    end
  end

  defp blank_reference_ast?(_), do: false

  defp blank_reference_ast_map?(%{"__build_failed__" => true}), do: false
  defp blank_reference_ast_map?(%{"__reset_canvas__" => true}), do: true

  defp blank_reference_ast_map?(ast) when is_map(ast) do
    roots = Autogenesis.AstRoots.roots(ast)

    roots == [] or
      (meaningful_ui_node_count(roots) == 0 and
         empty_ast_payload?(Map.get(ast, "state", %{})) and
         empty_ast_payload?(Map.get(ast, "actions", %{})) and
         empty_ast_payload?(Map.get(ast, "on_mount", [])) and
         empty_ast_payload?(Map.get(ast, "triggers", [])) and
         empty_ast_payload?(Map.get(ast, "scheduled_actions", [])))
  end

  defp meaningful_ui_node_count(nodes) when is_list(nodes) do
    nodes
    |> Enum.map(&meaningful_ui_node_count/1)
    |> Enum.sum()
  end

  defp meaningful_ui_node_count(%{"type" => type} = node)
       when type in ["Container", "Flex", "Stack"] do
    node
    |> Map.values()
    |> meaningful_ui_node_count()
  end

  defp meaningful_ui_node_count(%{"type" => type}) when type in ["EmptyState", "Skeleton"], do: 0

  defp meaningful_ui_node_count(%{"type" => type, "content" => content})
       when type in ["Text", "Heading", "Markdown", "Overline"] do
    if is_binary(content) and String.trim(content) != "", do: 1, else: 0
  end

  defp meaningful_ui_node_count(%{"type" => type}) when is_binary(type), do: 1

  defp meaningful_ui_node_count(node) when is_map(node) do
    node
    |> Map.values()
    |> meaningful_ui_node_count()
  end

  defp meaningful_ui_node_count(_), do: 0

  defp empty_ast_payload?(value) when value in [nil, %{}, []], do: true
  defp empty_ast_payload?(_), do: false

  def persist_evolution(active_build, new_json, prompt, user_id, opts \\ []) do
    # UX-AUDIT-9 M1 — A POINTER THE PAGE NO LONGER SHOWS IS ONE THE PLATFORM
    # STOPS READING. Deleting the block that rendered a bring list used to
    # leave `claims` valid and the rows in place, so the desk kept saying
    # three things were unclaimed and the day-before push kept telling Jo
    # about a salad she had nowhere left to look up. Pruned BEFORE the version
    # is written, so the history holds the tree that actually shipped.
    # Nothing here touches a record: what stops is the organising, not the
    # rows. See Autogenesis.Pointers for which way the reading test leans.
    {new_json, dropped} = Autogenesis.Pointers.prune_json(new_json)

    if dropped != [] do
      Logger.info(
        "build #{active_build.id}: dropped orphaned pointer(s) " <>
          Enum.map_join(dropped, ", ", fn {name, srcs} -> "#{name} (#{Enum.join(srcs, "/")})" end) <>
          " – nothing on the page renders them any more"
      )
    end

    current_version_count = Sandbox.count_app_versions_for_build(active_build.id)

    # BASELINE BACKFILL: the originally-generated code was never saved as a
    # version, so after the FIRST evolve the history was [evolved] — there was
    # nothing to undo *to* (canUndo stayed false: "undo after evolve doesn't
    # work"). Save the pre-evolve code as version 1 before appending the new
    # one. Also covers template clones and legacy builds.
    current_version_count =
      if current_version_count == 0 and is_binary(active_build.raw_code) and
           active_build.raw_code not in ["", "bad_code"] do
        {:ok, _} =
          Sandbox.create_app_version(%{
            build_id: active_build.id,
            prompt: active_build.prompt || "Original",
            raw_code: active_build.raw_code,
            version_number: 1
          })

        1
      else
        current_version_count
      end

    {:ok, _version} =
      Sandbox.create_app_version(%{
        build_id: active_build.id,
        prompt: prompt,
        raw_code: new_json,
        version_number: current_version_count + 1,
        # Plain-language what-changed for this version -> a readable history.
        changes: Process.get(:gen_changes),
        # Which audience surface the prompt targeted (nil for the base tree).
        audience: Keyword.get(opts, :audience)
      })

    # LINT (never blocks): same-named actions meaning different things on
    # different surfaces fragment the user's data across tabs (base
    # log_workout -> $state array, private log_workout -> "logs" collection).
    # Detected here because this is where the full doc (base + audience
    # forks) first exists; logged as a build metric to drive doctrine work.
    Autogenesis.SurfaceConsistency.log(active_build.id, new_json)

    # Same post-mount path as a fresh build: mount, SmokeCheck, and route any
    # real issue to fix_code (capped) before shipping. smoke_refine handles the
    # update_build + sync_schedules + load_state itself. (Quick publishes pass
    # smoke: :no_llm — one pass, no fix loop.)
    result = smoke_refine(active_build, new_json, user_id, 0, opts)

    # NOTE: no :builds list. Both consumers of this result — {:evolution_persisted}
    # → full_state and {:build_evolved} → build/ast/changes/versions — ignore it,
    # so computing list_builds here was a full DISTINCT+JOIN thrown away every
    # evolve. The launcher refreshes via the client's own `list_builds` message.
    result
  end

  # ====================================================================
  # DRAFT PUBLISH (Edit Mode publish gate)
  # ====================================================================

  @doc """
  QUICK PUBLISH — the synchronous path for drafts whose staged AST came only
  from mechanical node ops (insert / delete / move / restyle / version pick),
  never an AI evolve (`Draft.evolve_staged?/1` is the gate). Those diffs are
  platform-authored and valid by construction, so this skips the
  "updating…" broadcast and the smoke fix_code loop — one smoke pass still
  runs (smoke: :no_llm), and any surviving issue degrades deterministically,
  because it was pre-existing, not something the node op introduced.
  Publishing a pasted card should feel like saving, not building.

  Content seeds are NOT cleared here (clears_content_seeds?: false): unlike a
  draft evolve, no lower pass folded live `_c*` values into the staged AST,
  so clearing them would revert previously published inline text edits back
  to their original seeds.

  Returns :ok, or {:error, :publish_failed} with the draft left intact (the
  same crash contract as run_draft_publish — the owner's work survives and
  they can retry).
  """
  def publish_draft_quick(build, user_id, resume) do
    build_id = build.id
    draft = Autogenesis.Builds.Draft.get(build_id)

    case Autogenesis.Builds.Draft.ast_json(draft) do
      ast_json when is_binary(ast_json) ->
        try do
          fold_draft_overrides(build_id, Map.get(draft, "state_overrides") || %{}, false)

          result =
            persist_evolution(
              build,
              ast_json,
              Autogenesis.Builds.Draft.publish_prompt(draft),
              user_id,
              smoke: :no_llm
            )

          Autogenesis.Builds.Draft.clear(build_id)
          if resume, do: Autogenesis.Builds.Draft.start(build_id)

          # Same post-ship steps as the full path: rule repair + hot-swap.
          Autogenesis.Notifications.revalidate_rules_for_build(build_id)

          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "build_#{build_id}",
            {:build_evolved, result}
          )

          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "user_builds_#{build.owner_id}",
            {:evolution_persisted, result}
          )

          # AUTOMATIONS: the same after-save step as the full path.
          Autogenesis.AutomationEdit.after_publish(build_id)

          # MEDIA-AUDIT S2: the saved look is what the preview and poster show.
          Autogenesis.ShareArt.warm_later(build_id)

          :ok
        rescue
          e ->
            Logger.error(
              "quick publish failed for build #{build_id}: #{Exception.message(e)}"
            )

            {:error, :publish_failed}
        end

      _ ->
        # Nothing staged (a discard raced us) — just drop/restart the marker.
        Autogenesis.Builds.Draft.clear(build_id)
        if resume, do: Autogenesis.Builds.Draft.start(build_id)
        :ok
    end
  end

  @doc """
  Fold a draft's staged inline edits (state_overrides) into the live shared
  state. When the publish also ships a drafted AST, stale `_c*` content keys
  are dropped first — the new AST carries fresh content seeds (the same
  contract as clear_hoisted_state) and the owner's post-evolve inline edits
  ride in the overrides themselves, so nothing of theirs is lost. Returns the
  new shared state, or nil when there was nothing to fold / the fold failed.
  """
  def fold_draft_overrides(build_id, overrides, clears_content_seeds?, surfaces \\ ["internal"])
      when is_map(overrides) do
    # SURFACE-AWARE (Phase 6r3): when the publish clears content seeds, clear
    # them on EVERY surface row the draft's evolves touched (default: internal,
    # the pre-surface behavior). Overrides themselves still fold into the
    # internal row — inline owner writes are staged surface-untagged today.
    if clears_content_seeds? do
      surfaces
      |> Enum.uniq()
      |> Enum.reject(&(&1 == "internal"))
      |> Enum.each(fn surface ->
        Autogenesis.Builds.StateServer.update_on(build_id, surface, fn stored ->
          cleaned =
            stored
            |> Enum.reject(fn {k, _} -> is_binary(k) and String.starts_with?(k, "_c") end)
            |> Map.new()

          {cleaned, cleaned}
        end)
      end)
    end

    clear_internal? = clears_content_seeds? and "internal" in Enum.uniq(surfaces)

    # The headline as guests saw it, before the host's own words land on it:
    # a headline that WAS the event's name renames the event (`Headline`).
    headline_before = if Map.has_key?(overrides, Autogenesis.Headline.key()), do: Autogenesis.Headline.live(build_id)

    folded = do_fold_overrides(build_id, overrides, clear_internal?)
    if headline_before, do: Autogenesis.Headline.name_follows(build_id, headline_before, overrides)
    folded
  end

  defp do_fold_overrides(build_id, overrides, clear_internal?) do
    if map_size(overrides) == 0 and not clear_internal? do
      nil
    else
      case Autogenesis.Builds.StateServer.update(build_id, fn stored ->
             base =
               if clear_internal? do
                 stored
                 |> Enum.reject(fn {k, _} ->
                   is_binary(k) and String.starts_with?(k, "_c")
                 end)
                 |> Map.new()
               else
                 stored
               end

             ns = Map.merge(base, overrides)
             {ns, ns}
           end) do
        {:ok, ns} -> ns
        _ -> nil
      end
    end
  end

  @doc false
  # Body of a "publish_draft" job: ship the staged AST through the SAME
  # pipeline an evolve ships (version row + smoke check + update_build +
  # schedule sync), fold the staged inline edits into shared state, broadcast
  # to EVERYONE, and clear the draft. Runs on the :builds queue because
  # smoke_refine can route through fix_code (an LLM call) — too slow and too
  # crashy to run inside a channel handle_in.
  def run_draft_publish(%{"build_id" => build_id} = args, attempt, max_attempts) do
    build = Sandbox.get_build!(build_id)
    owner_id = build.owner_id
    user_id = Map.get(args, "user_id") || owner_id
    draft = Autogenesis.Builds.Draft.get(build_id)

    # Which audience surfaces this session's evolves touched — drives the
    # per-surface _c* clearing and which surface the publish mounts/smokes.
    audiences = Autogenesis.Builds.Draft.evolved_audiences(draft)
    primary_audience = List.last(audiences) || "internal"

    # Other owner devices show a "publishing…" timer while we ship. The PHASE
    # matters: the draft evolve already succeeded and the owner saw the result —
    # this is the ship step, and the UX must not re-dress it as generation.
    Phoenix.PubSub.broadcast(
      Autogenesis.PubSub,
      "user_builds_#{owner_id}",
      {:build_updating, build_id, %{phase: "publishing", audience: primary_audience}}
    )

    try do
      case Autogenesis.Builds.Draft.ast_json(draft) do
        ast_json when is_binary(ast_json) ->
          # Fold BEFORE persisting so the post-persist mount (smoke_refine →
          # load_state) already sees the owner's inline edits.
          fold_draft_overrides(
            build_id,
            Map.get(draft, "state_overrides") || %{},
            true,
            audiences
          )

          # PUBLISH IS SHIPPING, NOT BUILDING (Phase 6r3): the staged AST
          # already passed the full validator battery + finalize_ast when the
          # draft evolve produced it. One deterministic smoke pass still runs
          # (mount + degrade), but the fix_code LLM loop is skipped — it was
          # re-checking an already-validated doc (and, pre-surface-awareness,
          # checking the WRONG surface), turning every publish into a
          # generation-length wait after the owner had already seen success.
          result =
            persist_evolution(
              build,
              ast_json,
              Autogenesis.Builds.Draft.publish_prompt(draft),
              user_id,
              smoke: :no_llm,
              audience: primary_audience
            )
          Autogenesis.Builds.Draft.clear(build_id)
          # Publish-and-keep-editing: restart an empty session marker so the
          # owner's continuing edits keep staging instead of landing live.
          if Map.get(args, "resume") == true, do: Autogenesis.Builds.Draft.start(build_id)

          # TIME-SHAPE-PLAN §1: facts the publish could not write (the handler
          # tried them first and told the owner why) stay staged, and a shape
          # that was written without its page rebuilt in the draft gets its
          # rebuild now — after the page shipped, never racing it.
          case Map.get(args, "held_facts") do
            %{} = held when map_size(held) > 0 ->
              Autogenesis.Builds.Draft.restage_facts(build_id, held, Map.get(args, "held_rebuilt") == true)

            _ ->
              :ok
          end

          # ONE-PANEL-PLAN §4: and settings calls Save could not write.
          case Map.get(args, "held_settings") do
            [_ | _] = held -> Autogenesis.Builds.Draft.restage_settings(build_id, held)
            _ -> :ok
          end

          case Map.get(args, "then_rebuild") do
            instruction when is_binary(instruction) and instruction != "" ->
              evolve(Sandbox.get_build!(build_id), instruction, %{}, [], [], %{
                draft: false,
                audience: "internal",
                source: "platform"
              })

            _ ->
              :ok
          end

          # Rules referencing things the published AST renamed/removed get
          # repaired or paused — same post-ship step as a live evolve.
          Autogenesis.Notifications.revalidate_rules_for_build(build_id)

          # Everyone viewing the app hot-swaps to the published version.
          # `saved`: this evolve IS the owner's Save, so their line is the
          # Saved note with Play it through (WALK-LOG journey 7) – not the
          # generic evolve toast.
          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "build_#{build_id}",
            {:build_evolved, Map.put(result, :saved, true)}
          )

          Phoenix.PubSub.broadcast(
            Autogenesis.PubSub,
            "user_builds_#{owner_id}",
            {:evolution_persisted, result}
          )

          # AUTOMATIONS: a change an automation made while this draft was open,
          # to something the host had also changed in it, goes back on top.
          Autogenesis.AutomationEdit.after_publish(build_id)

          :ok

        _ ->
          # Nothing staged (a discard raced the queue) — just drop the marker.
          Autogenesis.Builds.Draft.clear(build_id)
          :ok
      end
    rescue
      e ->
        # Draft is intentionally NOT cleared on a crash — the owner's work
        # survives and they can retry publishing.
        handle_build_crash(:evolve, build, owner_id, e, attempt, max_attempts, __STACKTRACE__)
    end
  end

  # ====================================================================
  # TITLE
  # ====================================================================

  # THE ONE WRITER OF A TITLE BY A PERSON, and it checks for itself (Sep 17
  # 2026): the title is the event's address, share card and the subject of
  # every message and push, so it is a HOST's (owner or co-host). It used to
  # check nothing and trust its one caller, whose gate let anyone on the list
  # through. Returns {:ok, %{builds, active_build}} | {:error, message}.
  def save_title(build_id, new_title, current_active_build, user_id) when is_integer(build_id) do
    build = Sandbox.get_build!(build_id)

    with true <- Sandbox.host?(build, user_id) || {:error, "Only a host can rename this event."},
         {:ok, updated_build} <- Sandbox.update_build(build, %{title: new_title}) do
      # EVENT-PAGE-PLAN §3: the page's big title follows the new name, unless
      # the host typed their own headline there (Autogenesis.Headline).
      Autogenesis.Headline.follow_rename(build, build.title, new_title)

      new_active =
        if current_active_build && current_active_build.id == updated_build.id do
          updated_build
        else
          current_active_build
        end

      {:ok,
       %{
         builds: Sandbox.list_builds(user_id),
         active_build: new_active
       }}
    else
      {:error, %Ecto.Changeset{}} -> {:error, "Couldn't rename it – try a different name."}
      {:error, msg} -> {:error, msg}
    end
  end

  # ====================================================================
  # DELETION
  # ====================================================================

  def delete(build_id, current_active_build, user_id) do
    build = Sandbox.get_build!(build_id)
    {:ok, _} = Sandbox.delete_build(build)

    new_active =
      if current_active_build && current_active_build.id == build.id do
        nil
      else
        current_active_build
      end

    %{
      builds: Sandbox.list_builds(user_id),
      active_build: new_active
    }
  end

  # ====================================================================
  # VERSIONS
  # ====================================================================

  def apply_version(active_build, versions, index) do
    version = Enum.at(versions, index)

    # PERSIST the selection. The old ephemeral Map.put meant undo only changed
    # what the requesting client saw: the DB kept the latest code, so a rejoin
    # (or any action, which decodes raw_code from the DB) snapped back — the
    # other half of "undo/redo doesn't work".
    {:ok, updated_build} = Sandbox.update_build(active_build, %{raw_code: version.raw_code})
    sync_schedules(active_build.id, version.raw_code)

    %{
      build: updated_build,
      ast: decode_ast(version.raw_code),
      index: index
    }
  end

  # ====================================================================
  # LOCATION ENRICHMENT (post-generation)
  # The LLM cannot know the device's coordinates — it routes to the "weather"
  # topic but must NOT invent lat/lon. After generation we walk the AST and fill
  # real coordinates from user_context into any location-dependent topic's params
  # (fetch_data / subscribe_notification actions). user_context arrives from the
  # client as string keys (%{"lat" => _, "lon" => _}).
  # ====================================================================

  @doc """
  Decode a generated AST JSON string, inject device location, re-encode. If the
  JSON is invalid or no coords are available, returns the input unchanged so the
  normal fix/finalize path still runs.
  """
  def inject_location_into_json(raw_json, user_context) when is_binary(raw_json) do
    case Jason.decode(raw_json) do
      {:ok, ast} when is_map(ast) ->
        case Jason.encode(inject_location(ast, user_context)) do
          {:ok, encoded} -> encoded
          _ -> raw_json
        end

      _ ->
        raw_json
    end
  end

  def inject_location_into_json(raw_json, _), do: raw_json

  @doc """
  Walk a decoded AST and mark location-dependent topics as following the device.
  The canonical AST does not persist precise device coordinates;
  `localize_for_session/2` injects them into the per-client copy on join.
  """
  def inject_location(ast, user_context) when is_map(ast) do
    case extract_coords(user_context) do
      {lat, lon} ->
        actions = Map.get(ast, "actions", %{})

        # Resolve the city name only when an action will actually use it
        # (weather without a display name, or news in local mode) — the
        # reverse-geocode is cached but still a network call on cold cache.
        city = if needs_city?(actions), do: Autogenesis.Geo.city_name(lat, lon), else: nil

        patched =
          Map.new(actions, fn {id, action} ->
            {id, inject_into_action(action, lat, lon, city)}
          end)

        Map.put(ast, "actions", patched)

      nil ->
        ast
    end
  end

  def inject_location(ast, _), do: ast

  @doc """
  Per-JOIN (runtime) localization. Unlike `inject_location` — which bakes coords
  once at create/edit/clone and only FILLS missing ones — this OVERWRITES the
  coords of every `follow_device` weather action with the joining client's
  current device coordinates, so weather tracks where the user actually is
  (they relocate, switch devices, or had location off at creation and turned it
  on later). A PINNED named-city action (coords, no follow_device flag) is left
  alone. A no-op when the client sent no coordinates, so the baked coords (if
  any) still serve.
  """
  def localize_for_session(ast, user_context) when is_map(ast) do
    case extract_coords(user_context) do
      {lat, lon} ->
        {city0, country} = reverse_place(lat, lon)
        actions = Map.get(ast, "actions", %{})
        city = if has_following_weather?(actions), do: city0, else: nil

        patched =
          Map.new(actions, fn {id, action} -> {id, relocate_action(action, lat, lon, city)} end)

        ast
        |> Map.put("actions", patched)
        # De-US-center weather (units), news (edition) and tv (country) for the
        # viewer's country. No-op when the country is unknown.
        |> inject_locale(Autogenesis.Locale.from_country(country))

      nil ->
        ast
    end
  end

  def localize_for_session(ast, _), do: ast

  # Topics whose params session localization can touch: relocation (weather /
  # air_quality follow_device + coord fills), locale injection (weather units,
  # news edition, tv country), and local-scope coord fills (sports / places).
  @session_localized_topics ~w(weather air_quality news tv sports places)

  @doc """
  Should THIS dispatched action trigger per-session localization? The dispatch
  path localizes lazily — `localize_for_session` costs a cached reverse-geocode
  lookup, which is waste for the overwhelming majority of dispatches
  (add_note, toggles, CRUD). True when the action's own tree contains a
  location/locale-dependent fetch, when it can ROUTE into other named actions
  we haven't inspected (a "dispatch" step — conservative), or when the AST has
  triggers carrying such fetches (triggers execute against the same context
  AST this dispatch supplies).
  """
  def dispatch_needs_localization?(action, ast \\ nil)

  def dispatch_needs_localization?(action, ast) when is_map(action) do
    action_touches_location?(action) or triggers_touch_location?(ast)
  end

  def dispatch_needs_localization?(_action, _ast), do: false

  defp action_touches_location?(%{"type" => t, "topic" => topic})
       when t in ["fetch_data", "subscribe_notification"] and
              topic in @session_localized_topics,
       do: true

  defp action_touches_location?(%{"type" => "sequence", "steps" => steps}) when is_list(steps),
    do: Enum.any?(steps, &action_touches_location?/1)

  defp action_touches_location?(%{"type" => "conditional"} = a),
    do:
      Enum.any?(
        List.wrap(a["on_true"]) ++ List.wrap(a["on_false"]),
        &action_touches_location?/1
      )

  # A value-routing "dispatch" reaches named actions resolved at execute time
  # from the context AST — we can't cheaply know what's behind them, so
  # localize. (Inline case lists are still walked precisely.)
  defp action_touches_location?(%{"type" => "dispatch"} = a) do
    inline_steps =
      (Map.get(a, "cases", %{}) |> Map.values()) ++ [Map.get(a, "default")]

    Enum.any?(inline_steps, fn
      steps when is_list(steps) -> Enum.any?(steps, &action_touches_location?/1)
      # A named action id (or nil) — conservative when it's a reference.
      id when is_binary(id) -> true
      _ -> false
    end)
  end

  defp action_touches_location?(_), do: false

  defp triggers_touch_location?(%{"triggers" => triggers}) when is_list(triggers) do
    Enum.any?(triggers, fn
      %{"do" => steps} when is_list(steps) -> Enum.any?(steps, &action_touches_location?/1)
      _ -> false
    end)
  end

  defp triggers_touch_location?(_), do: false

  # {city, country_code} from one cached reverse-geocode (country_code uppercase).
  defp reverse_place(lat, lon) do
    case Autogenesis.Geo.reverse(lat, lon) do
      {:ok, place} -> {place["city"], place["country_code"]}
      _ -> {nil, nil}
    end
  end

  defp inject_locale(ast, nil), do: ast

  defp inject_locale(ast, locale) do
    actions = Map.get(ast, "actions", %{})
    patched = Map.new(actions, fn {id, action} -> {id, apply_locale(action, locale)} end)
    Map.put(ast, "actions", patched)
  end

  # Weather: the viewer's units apply to ANY city's weather (fill if unset).
  defp apply_locale(%{"type" => t, "topic" => "weather", "params" => p} = a, locale)
       when t in ["fetch_data", "subscribe_notification"] and is_map(p) do
    Map.put(a, "params", Map.put_new(p, "units", locale["units"]))
  end

  # Air quality: pick the AQI standard from the viewer's country (US scale in the
  # US, European scale elsewhere) — only when the app didn't pin one.
  defp apply_locale(%{"type" => t, "topic" => "air_quality", "params" => p} = a, locale)
       when t in ["fetch_data", "subscribe_notification"] and is_map(p) do
    standard = if locale["gl"] == "US", do: "us", else: "european"
    Map.put(a, "params", Map.put_new(p, "standard", standard))
  end

  # News: the viewer's Google News edition (language + country) for every feed.
  defp apply_locale(%{"type" => t, "topic" => "news", "params" => p} = a, locale)
       when t in ["fetch_data", "subscribe_notification"] and is_map(p) do
    params =
      p
      |> Map.put_new("hl", locale["hl"])
      |> Map.put_new("gl", locale["gl"])
      |> Map.put_new("ceid", locale["ceid"])

    Map.put(a, "params", params)
  end

  # TV: only a {"country":"local"} marker is localized — a literal country
  # ("country":"JP") is a deliberate choice and is left alone.
  defp apply_locale(
         %{"type" => t, "topic" => "tv", "params" => %{"country" => "local"} = p} = a,
         locale
       )
       when t in ["fetch_data", "subscribe_notification"] do
    Map.put(a, "params", Map.put(p, "country", locale["gl"]))
  end

  defp apply_locale(%{"type" => "sequence", "steps" => steps} = a, locale) when is_list(steps) do
    Map.put(a, "steps", Enum.map(steps, &apply_locale(&1, locale)))
  end

  defp apply_locale(action, _locale), do: action

  # True when any action is a device-following weather fetch (or one nested in a
  # sequence) OR a local-news marker — i.e. something whose display city should
  # be refreshed to the current location.
  defp has_following_weather?(actions) when is_map(actions) do
    actions |> Map.values() |> Enum.any?(&following_or_local?/1)
  end

  defp has_following_weather?(_), do: false

  defp following_or_local?(%{"type" => t, "topic" => topic, "params" => p})
       when t in ["fetch_data", "subscribe_notification"] and topic in ["weather", "air_quality"] and
              is_map(p),
       do: p["follow_device"] == true or not (is_number(p["lat"]) and is_number(p["lon"]))

  defp following_or_local?(%{"type" => t, "topic" => "news"} = a)
       when t in ["fetch_data", "subscribe_notification"],
       do: local_news_marker?(a["params"] || %{})

  defp following_or_local?(%{"type" => "sequence", "steps" => steps}) when is_list(steps),
    do: Enum.any?(steps, &following_or_local?/1)

  defp following_or_local?(%{"type" => "conditional"} = action),
    do:
      Enum.any?(
        List.wrap(action["on_true"]) ++ List.wrap(action["on_false"]),
        &following_or_local?/1
      )

  defp following_or_local?(_), do: false

  # Overwrite a follow_device weather action's coords (and refresh its city name)
  # with the live device location; fill+mark one that has no coords yet; recurse
  # sequences; refresh local-news city. Leave pinned cities and everything else.
  defp relocate_action(
         %{"type" => type, "topic" => topic, "params" => params} = action,
         lat,
         lon,
         city
       )
       when type in ["fetch_data", "subscribe_notification"] and
              topic in ["weather", "air_quality"] and is_map(params) do
    follows? = params["follow_device"] == true
    has_coords? = is_number(params["lat"]) and is_number(params["lon"])
    dynamic? = dynamic_coord?(params["lat"]) or dynamic_coord?(params["lon"])

    cond do
      # App-driven coords ($state/$local refs) — never touch.
      dynamic? ->
        action

      follows? or not has_coords? ->
        params =
          params
          |> Map.put("lat", lat)
          |> Map.put("lon", lon)
          |> Map.put("follow_device", true)

        params = if is_binary(city), do: Map.put(params, "name", city), else: params
        Map.put(action, "params", params)

      true ->
        action
    end
  end

  defp relocate_action(
         %{"type" => type, "topic" => topic, "params" => %{"scope" => "local"} = p} = action,
         lat,
         lon,
         _city
       )
       when type in ["fetch_data", "subscribe_notification"] and topic in ["sports", "places"] do
    if Map.has_key?(p, "lat") and Map.has_key?(p, "lon") do
      action
    else
      Map.put(action, "params", p |> Map.put("lat", lat) |> Map.put("lon", lon))
    end
  end

  defp relocate_action(%{"type" => type, "topic" => "news"} = action, _lat, _lon, city)
       when type in ["fetch_data", "subscribe_notification"] do
    params = action["params"] || %{}

    if is_binary(city) and local_news_marker?(params) do
      Map.put(action, "params", Map.put(params, "location", city))
    else
      action
    end
  end

  defp relocate_action(%{"type" => "sequence", "steps" => steps} = action, lat, lon, city)
       when is_list(steps) do
    Map.put(action, "steps", Enum.map(steps, &relocate_action(&1, lat, lon, city)))
  end

  defp relocate_action(%{"type" => "conditional"} = action, lat, lon, city) do
    action
    |> Map.update("on_true", [], fn steps ->
      Enum.map(List.wrap(steps), &relocate_action(&1, lat, lon, city))
    end)
    |> Map.update("on_false", [], fn steps ->
      Enum.map(List.wrap(steps), &relocate_action(&1, lat, lon, city))
    end)
  end

  defp relocate_action(action, _lat, _lon, _city), do: action

  # A coord the APP supplies at runtime from state ("$state.place.lat",
  # "$local.x") — location injection must leave these alone.
  defp dynamic_coord?(v), do: is_binary(v) and String.starts_with?(v, "$")

  defp needs_city?(actions) when is_map(actions) do
    actions |> Map.values() |> Enum.any?(&action_needs_city?/1)
  end

  defp needs_city?(_), do: false

  defp action_needs_city?(%{"type" => t, "topic" => topic} = action)
       when t in ["fetch_data", "subscribe_notification"] do
    params = action["params"] || %{}

    case topic do
      "weather" -> blank_or_placeholder?(params["name"])
      "air_quality" -> blank_or_placeholder?(params["name"])
      "news" -> local_news_marker?(params)
      _ -> false
    end
  end

  defp action_needs_city?(%{"type" => "sequence", "steps" => steps}) when is_list(steps),
    do: Enum.any?(steps, &action_needs_city?/1)

  defp action_needs_city?(%{"type" => "conditional"} = action),
    do:
      Enum.any?(
        List.wrap(action["on_true"]) ++ List.wrap(action["on_false"]),
        &action_needs_city?/1
      )

  defp action_needs_city?(_), do: false

  # A news action opts into local mode by carrying an empty "location" param
  # (the template/LLM marker meaning "the user's city goes here"), or by
  # having no params at all.
  defp local_news_marker?(params) do
    case params do
      %{"location" => loc} -> blank_or_placeholder?(loc)
      p when map_size(p) == 0 -> true
      _ -> false
    end
  end

  defp blank_or_placeholder?(v),
    do: not is_binary(v) or String.trim(v) == "" or v == "Location"

  # Pull coords from user_context regardless of string/atom keys.
  defp extract_coords(%{"lat" => lat, "lon" => lon}) when is_number(lat) and is_number(lon),
    do: {lat, lon}

  defp extract_coords(%{lat: lat, lon: lon}) when is_number(lat) and is_number(lon),
    do: {lat, lon}

  defp extract_coords(_), do: nil

  # Mark a location-dependent action for per-session localization (unless it is
  # pinned or app-driven), plus a coarse display city when none was provided.
  # Precise coordinates are deliberately absent from the persisted AST.
  defp inject_into_action(%{"type" => type, "topic" => topic} = action, _lat, _lon, city)
       when type in ["fetch_data", "subscribe_notification"] and
              topic in @location_dependent_topics do
    params = action["params"] || %{}

    # A weather action with NO coords is a "local/here" request (the LLM/template
    # marker) — fill the device coords AND mark it follow_device so the runtime
    # re-localizes it on every join (the user can relocate). A weather action that
    # already has numeric coords is a PINNED named city ("weather in Tokyo") and is
    # left untouched. A weather action whose coords are $-refs ("$state.place.lat")
    # is APP-DRIVEN (a city picker / emergent trip) — leave it entirely alone so we
    # never clobber the binding the app resolves at runtime.
    params =
      cond do
        dynamic_coord?(params["lat"]) or dynamic_coord?(params["lon"]) ->
          params

        is_number(params["lat"]) and is_number(params["lon"]) ->
          params

        true ->
          params
          |> Map.delete("lat")
          |> Map.delete("lon")
          |> Map.put("follow_device", true)
      end

    params =
      if is_binary(city) and blank_or_placeholder?(params["name"]) do
        Map.put(params, "name", city)
      else
        params
      end

    Map.put(action, "params", params)
  end

  # Local sports/places: a {scope: "local"} action wants the device coords so the
  # provider can resolve the user's nearest team / nearby POIs. Skip if the app
  # already supplies coords (e.g. a city picker passing $state.place.lat).
  defp inject_into_action(
         %{"type" => type, "topic" => topic, "params" => %{"scope" => "local"} = p} = action,
         lat,
         lon,
         _city
       )
       when type in ["fetch_data", "subscribe_notification"] and topic in ["sports", "places"] do
    if Map.has_key?(p, "lat") and Map.has_key?(p, "lon") do
      action
    else
      Map.put(action, "params", p |> Map.put("lat", lat) |> Map.put("lon", lon))
    end
  end

  # Local news: fill the empty "location" marker with the device's city. If
  # we couldn't resolve a city, leave the params alone — the resolver then
  # falls through to the action's query/category fallback (if any).
  defp inject_into_action(%{"type" => type, "topic" => "news"} = action, _lat, _lon, city)
       when type in ["fetch_data", "subscribe_notification"] do
    params = action["params"] || %{}

    if is_binary(city) and local_news_marker?(params) do
      Map.put(action, "params", Map.put(params, "location", city))
    else
      action
    end
  end

  defp inject_into_action(%{"type" => "sequence", "steps" => steps} = action, lat, lon, city)
       when is_list(steps) do
    Map.put(action, "steps", Enum.map(steps, &inject_into_action(&1, lat, lon, city)))
  end

  defp inject_into_action(%{"type" => "conditional"} = action, lat, lon, city) do
    action
    |> Map.update("on_true", [], fn steps ->
      Enum.map(List.wrap(steps), &inject_into_action(&1, lat, lon, city))
    end)
    |> Map.update("on_false", [], fn steps ->
      Enum.map(List.wrap(steps), &inject_into_action(&1, lat, lon, city))
    end)
  end

  defp inject_into_action(action, _lat, _lon, _city), do: action
end
