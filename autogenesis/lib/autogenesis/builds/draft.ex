defmodule Autogenesis.Builds.Draft do
  @moduledoc """
  DRAFT ISOLATION for Edit Mode — the publish gate.

  While the owner has an edit session open, their changes accumulate here
  instead of landing live: evolved ASTs go to `"ast"` (a finalized JSON string,
  same form as builds.raw_code) and inline owner writes (EditInline text, image
  swaps, whole-array row edits — everything that flows through
  `update_owner_field`) go to `"state_overrides"`. Viewers keep seeing the
  published app untouched; only the owner's sockets get the draft overlaid.

  Publish folds both into the live build through the same paths an evolve uses
  (version row, smoke check, state fold + broadcast); discard just drops this
  record. Either way the entry is cleared.

  DELIBERATELY NOT STAGED (the data-vs-design line): collection row ops and
  normal `dispatch_action` state changes are user DATA, not page design — they
  stay live even mid-session, because forking durable shared records per draft
  would risk eating writes viewers made concurrently.

  Storage: one per-build entry in `Sandbox.Store` under the `"draft"` key —
  no migration, and it rides the existing store upsert. A cleared draft is
  written as `%{"active" => false}` (Store has no delete).

  WRITE MECHANICS: draft writes use `Store.put_quiet` (no per-write PubSub
  broadcast — nothing consumes it), and undo/redo SNAPSHOTS live in their own
  slot rows ("draft_snap:<n>") with only small metadata in the draft row — so
  every mutation writes two bounded rows (current draft + one snapshot)
  instead of one row dragging every snapshot (~10 ASTs) along. See the
  SESSION UNDO section for the slot invariants.
  """

  alias Autogenesis.Sandbox

  @store_key "draft"
  @empty %{"active" => true, "ast" => nil, "state_overrides" => %{}}

  @doc "The active draft map, or nil when no edit session is staged."
  def get(build_id) do
    case Sandbox.Store.get_raw(build_id, @store_key) do
      %{"active" => true} = draft -> draft
      _ -> nil
    end
  end

  def active?(build_id), do: get(build_id) != nil

  @doc "True when the draft actually holds something to publish/discard."
  def has_changes?(nil), do: false

  def has_changes?(draft) when is_map(draft) do
    is_binary(Map.get(draft, "ast")) or
      (is_map(Map.get(draft, "state_overrides")) and
         map_size(Map.get(draft, "state_overrides")) > 0) or
      map_size(facts(draft)) > 0 or
      map_size(look(draft)) > 0 or
      settings(draft) != [] or
      list_ops(draft) != []
  end

  def has_changes?(_), do: false

  # ====================================================================
  # THE ARTWORK WAITS FOR SAVE TOO (owner, Sep 24 2026 – WALK-LOG journey 7)
  #
  # The Look sheet says "save to make it live", and its colours and fonts
  # did wait – but its Artwork row (the picture, Quiet/Bold/Photo/None, the
  # height, the words over the artwork) wrote the live event at once. On an
  # event guests have, a new cover was live before the host saved. So while a
  # draft is open those fields are staged here – "look", the `Build`
  # attributes as strings – shown on the owner's own view, written on Publish,
  # dropped on Discard, and undone like any other step.
  # ====================================================================

  @doc "The staged artwork fields (`\"cover_image\"`, `\"motif_variant\"`, …), possibly empty."
  def look(nil), do: %{}

  def look(draft) when is_map(draft) do
    case Map.get(draft, "look") do
      %{} = l -> l
      _ -> %{}
    end
  end

  def look(_), do: %{}

  @doc "Stage artwork fields (atom or string keys) as one undoable step."
  def put_look(build_id, attrs) when is_map(attrs) do
    current = get(build_id) || @empty
    staged = Map.merge(look(current), Map.new(attrs, fn {k, v} -> {to_string(k), v} end))

    draft =
      current
      |> push_undo(build_id, "look")
      |> Map.put("look", staged)
      |> touch()

    Sandbox.Store.put_quiet(build_id, @store_key, draft)
    draft
  end

  @doc """
  Take some staged artwork fields out – the cover picture went live
  (UX-AUDIT-11, owner Sep 24 2026), so a picture or a style held from before
  must not come back over it at Save.
  """
  def unstage_look(build_id, keys) when is_list(keys) do
    with %{} = draft <- get(build_id),
         %{} = staged <- Map.get(draft, "look"),
         true <- Enum.any?(keys, &Map.has_key?(staged, &1)) do
      Sandbox.Store.put_quiet(build_id, @store_key, Map.put(draft, "look", Map.drop(staged, keys)))
    end

    :ok
  end

  @doc "Take the staged artwork out without an undo step – Publish wrote it."
  def drop_look(build_id) do
    case get(build_id) do
      nil -> :ok
      draft ->
        Sandbox.Store.put_quiet(build_id, @store_key, Map.delete(draft, "look"))
        :ok
    end
  end

  @doc "Open an edit session: create the (empty) draft marker if none exists."
  def start(build_id) do
    case get(build_id) do
      nil ->
        draft = touch(@empty)
        Sandbox.Store.put_quiet(build_id, @store_key, draft)
        draft

      draft ->
        draft
    end
  end

  # Stamp the last-mutation time — the resume banner's "unpublished changes
  # from N ago" reads this.
  defp touch(draft),
    do: Map.put(draft, "touched_at", DateTime.utc_now() |> DateTime.to_iso8601())

  @doc "ISO timestamp of the draft's last mutation (nil for no draft)."
  def touched_at(nil), do: nil
  def touched_at(draft), do: Map.get(draft, "touched_at")

  @doc """
  AI-DOOR-PLAN: an accepted idea landed in this draft instead of on the page
  (guests have the event). Its label is kept so the desk can say what is
  waiting – "Photo wall is waiting in your edits". Lives in the draft row, so
  Publish and Discard clear it with everything else.
  """
  def note_waiting(build_id, label) when is_binary(label) do
    case get(build_id) do
      nil ->
        :ok

      draft ->
        waiting = ((Map.get(draft, "waiting") || []) ++ [String.slice(label, 0, 80)]) |> Enum.uniq() |> Enum.take(-10)
        Sandbox.Store.put_quiet(build_id, @store_key, draft |> Map.put("waiting", waiting) |> touch())
        :ok
    end
  end

  def note_waiting(_build_id, _label), do: :ok

  @doc "What landed in this draft from the desk and is waiting to be looked at."
  def waiting(nil), do: []
  def waiting(draft), do: List.wrap(Map.get(draft, "waiting"))

  # ====================================================================
  # A WHOLE-PAGE REWRITE IN FLIGHT (owner, Sep 29 2026: "for a full
  # generation, lets just lock manual edits at that point").
  #
  # A full rewrite answers with a whole new page built from the draft as it
  # stood when it began, so anything done to the page by hand meanwhile would
  # be replaced when it lands. While one runs, the page is the rewrite's: the
  # channel refuses hand edits to it (`Hosting.page_locked_reply/2`), the app
  # greys them, and an accepted add waits to land after it
  # (`AdditionRunner`). The details, settings and everything else not on the
  # page stay live. The small lanes need none of this – they land on the
  # draft as it is when they finish (`Builds.run_evolution`'s rebase).
  #
  # Its own store row, not a draft field: every draft write would otherwise
  # have to carry it. Aged out after a few minutes, so a crashed job can never
  # leave a page locked.
  # ====================================================================

  @rewriting_key "draft_rewriting"
  @rewriting_ttl_s 360

  @doc "Mark a whole-page rewrite as running on this event's draft."
  def mark_rewriting(build_id, user_id \\ nil) do
    Sandbox.Store.put_quiet(build_id, @rewriting_key, %{"at" => System.system_time(:second), "by" => user_id})
    :ok
  end

  @doc "The rewrite landed, failed or was dropped."
  def clear_rewriting(build_id) do
    Sandbox.Store.put_quiet(build_id, @rewriting_key, %{"at" => nil})
    :ok
  end

  @doc "Is a whole-page rewrite running on this event's draft right now?"
  def rewriting?(build_id) do
    case Sandbox.Store.get_raw(build_id, @rewriting_key) do
      %{"at" => at} when is_integer(at) -> System.system_time(:second) - at < @rewriting_ttl_s
      _ -> false
    end
  rescue
    _ -> false
  end

  @doc """
  What the PAGE of a draft is, as one comparable value: its tree and the
  words typed onto it. Settings, facts and the look staged beside it are not
  the page, and moving them does not move this.
  """
  def page_sig(nil), do: nil

  def page_sig(draft) when is_map(draft) do
    words =
      (Map.get(draft, "state_overrides") || %{})
      |> Enum.filter(fn {k, _} -> content_key?(k) end)
      |> Enum.sort()

    :erlang.phash2({Map.get(draft, "ast"), words})
  end

  @doc """
  Undo ONE ask's landing, and only while it is still the latest step – the
  Undo on the reply under Make it yours' Ask box. `{:ok, draft, kind}`, or
  `{:error, :moved}` once anything else has happened to the page since.
  """
  def undo_ask(build_id, token) do
    if ask_on_top?(build_id, token), do: undo_all_of(build_id, token), else: {:error, :moved}
  end

  # An ask can land in more than one step – a change, then the look asked
  # beside it (stress set 5, Sep 30 2026). The reply's one Undo takes back
  # every step of it still on top.
  defp undo_all_of(build_id, token) do
    case undo(build_id) do
      {:ok, _, _} = ok -> if ask_on_top?(build_id, token), do: undo_all_of(build_id, token), else: ok
      other -> other
    end
  end

  @doc "Is this ask's landing still the draft's latest step?"
  def ask_on_top?(build_id, token) when is_binary(token) and token != "" do
    match?(%{"undo" => [%{"ask" => ^token} | _]}, get(build_id))
  end

  def ask_on_top?(_build_id, _token), do: false

  @doc """
  Stage a finalized AST (JSON string) — a draft evolve, quick node op, or
  history pick. `kind` tags the step in the session UNDO stack ("evolve" |
  "node_op" | "version_pick"), so undoing an evolve can fire the acceptance
  "reverted" telemetry that undoing a node op must not.

  Opts:
    * prune_content_overrides: true — drop staged `_c*` content overrides in
      the SAME write (a draft evolve's lower pass just folded them into the
      new AST's fresh seeds; a stale `_cN` must not shadow them). Folding it
      here saves the second full draft-row write clear_content_overrides
      used to cost on every draft evolve.
    * audience: "internal" | "external" — which surface an
      "evolve" step targeted. Accumulated (uniq) so publish can clear that
      surface's stale `_c*` seeds and mount/smoke the right surface
      (see Builds.run_draft_publish). Ignored for non-evolve kinds.
    * ask: a token – this step is the landing of one Make it yours ask, and
      the ask's reply may undo exactly it (`undo_ask/2`).
  """
  def put_ast(build_id, ast_json, kind \\ "edit", opts \\ []) when is_binary(ast_json) do
    draft =
      (get(build_id) || @empty)
      |> push_undo(build_id, kind, Keyword.get(opts, :ask))
      |> Map.put("ast", ast_json)
      |> mark_evolve(kind)
      |> mark_audience(kind, Keyword.get(opts, :audience))
      |> maybe_prune_content_overrides(Keyword.get(opts, :prune_content_overrides, false))
      # THE HOST'S OWN WORDS an ask rewrote (`WordsEdit.host_words/2`): staged
      # as their inline edit is, in this same write – one undo step with the
      # page, folded into the live event on Save.
      |> then(fn d ->
        case Keyword.get(opts, :overrides) do
          %{} = words when map_size(words) > 0 -> Map.update(d, "state_overrides", words, &Map.merge(&1, words))
          _ -> d
        end
      end)
      |> then(fn d -> if Keyword.get(opts, :facts_page) == true, do: Map.put(d, "facts_page_rebuilt", true), else: d end)
      |> touch()

    Sandbox.Store.put_quiet(build_id, @store_key, draft)
    draft
  end

  # ====================================================================
  # STAGED FACTS (TIME-SHAPE-PLAN §1) — the edit box in edit mode.
  #
  # A host who types "move it to the 12th" while editing is changing a
  # PLATFORM FACT, not the page. The door's answer is to stage it here, next
  # to the page changes, show it as its own line in the Publish step, write
  # it on Publish (through `FactChange.apply`, the writers Settings uses) and
  # drop it on Discard. Publish is the confirmation, so there is no second one.
  #
  # "facts" holds a NORMALIZED `FactChange` map — the whole staged set, which
  # the caller merges and re-normalizes against the live event before
  # writing, so a request that moves the date back to what it already is
  # un-stages it instead of staging a no-op. It rides the undo snapshots like
  # the AST does.
  #
  # "facts_page_rebuilt" is true once the page rebuild a staged SHAPE change
  # needs has landed in this draft, so Publish does not rebuild it twice.
  # Staging a different shape resets it; undo restores it with the AST it
  # belongs to.
  # ====================================================================

  @doc "The staged fact change (a normalized `FactChange` map, possibly empty)."
  def facts(nil), do: %{}

  def facts(draft) when is_map(draft) do
    case Map.get(draft, "facts") do
      %{} = f -> f
      _ -> %{}
    end
  end

  def facts(_), do: %{}

  @doc "Has the page rebuild for the staged shape change already landed in this draft?"
  def facts_page_rebuilt?(nil), do: false
  def facts_page_rebuilt?(draft) when is_map(draft), do: Map.get(draft, "facts_page_rebuilt") == true
  def facts_page_rebuilt?(_), do: false

  @doc """
  Replace the staged fact change with `facts` (the caller's merged,
  normalized set) as one undoable step. An empty map un-stages everything.
  """
  def put_facts(build_id, facts) when is_map(facts) do
    current = get(build_id) || @empty
    shape_changed? = Map.get(facts(current), "shape") != Map.get(facts, "shape")

    draft =
      current
      |> push_undo(build_id, "facts")
      |> Map.put("facts", facts)
      |> then(fn d -> if shape_changed?, do: Map.put(d, "facts_page_rebuilt", false), else: d end)
      |> touch()

    Sandbox.Store.put_quiet(build_id, @store_key, draft)
    draft
  end

  @doc """
  Take the staged facts out of the draft WITHOUT an undo step — Publish
  wrote them, so they are no longer the session's to undo.
  """
  def drop_facts(build_id) do
    case get(build_id) do
      nil ->
        :ok

      draft ->
        Sandbox.Store.put_quiet(build_id, @store_key, Map.drop(draft, ["facts", "facts_page_rebuilt"]))
        :ok
    end
  end

  @doc """
  Put facts back after a Publish that shipped the page but could not write
  them (votes would be dropped, a username is missing). No undo step: the
  host did not make a new change, the platform kept one. Opens a draft when
  the Publish ended the session, so the change is still waiting rather than
  lost.
  """
  def restage_facts(build_id, facts, rebuilt? \\ false)

  def restage_facts(build_id, facts, rebuilt?) when is_map(facts) and map_size(facts) > 0 do
    draft =
      (get(build_id) || @empty)
      |> Map.put("facts", facts)
      |> Map.put("facts_page_rebuilt", rebuilt? == true)
      |> touch()

    Sandbox.Store.put_quiet(build_id, @store_key, draft)
    draft
  end

  def restage_facts(_build_id, _facts, _rebuilt?), do: nil

  # ====================================================================
  # THE EVENT'S SETTINGS WAIT FOR SAVE TOO (ONE-PANEL-PLAN §4, owner Sep 26
  # 2026). Make it yours, edit mode and Settings are one panel, and
  # everything in it waits for Save – the day, the place, the RSVPs, privacy,
  # photos, who it is shown to. Settings keeps its own writers: each save it
  # makes while the panel is open is kept here AS THE CALL IT WAS ("settings":
  # an ordered list of `%{"op", "params"}`), and Save runs them in order
  # through the same handlers (`Autogenesis.StagedSettings`), so every rule and
  # every consequence of a settings save is the one it always had. In the
  # meantime the host's own screen draws the event as the calls would leave it
  # (`StagedSettings.preview/2`). A step like any other: undone, discarded,
  # and dropped once Save wrote it.
  # ====================================================================

  @doc "The staged settings calls, oldest first (possibly empty)."
  def settings(nil), do: []

  def settings(draft) when is_map(draft) do
    case Map.get(draft, "settings") do
      list when is_list(list) -> Enum.filter(list, &match?(%{"op" => op} when is_binary(op), &1))
      _ -> []
    end
  end

  def settings(_), do: []

  @doc """
  Stage one settings call (`op` + its params) as one undoable step. Opens a
  draft when none is open – a desk card staging a detail, like a page fix.
  """
  def put_setting(build_id, op, params) when is_binary(op) and is_map(params) do
    current = get(build_id) || touch(@empty)

    draft =
      current
      |> push_undo(build_id, "settings")
      |> Map.put("settings", settings(current) ++ [%{"op" => op, "params" => params}])
      |> touch()

    Sandbox.Store.put_quiet(build_id, @store_key, draft)
    draft
  end

  @doc """
  Replace the draft's page INSIDE the step just taken – no undo entry of its
  own. For the platform following a staged setting (the group's vote coming
  onto the page, `GroupPicks.follow_in_draft/3`), so one undo takes back the
  setting and its vote together. Nil when no draft is open.
  """
  def amend_ast(build_id, ast_json) when is_binary(ast_json) do
    case get(build_id) do
      nil ->
        nil

      draft ->
        draft = draft |> Map.put("ast", ast_json) |> touch()
        Sandbox.Store.put_quiet(build_id, @store_key, draft)
        draft
    end
  end

  @doc "Take the staged settings out without an undo step – Save wrote them."
  def drop_settings(build_id) do
    case get(build_id) do
      nil ->
        :ok

      draft ->
        Sandbox.Store.put_quiet(build_id, @store_key, Map.delete(draft, "settings"))
        :ok
    end
  end

  @doc """
  Put back the settings calls Save could not write (a day that passed in the
  meantime), so they are still waiting rather than lost. No undo step. Opens a
  draft when the Save ended the session.
  """
  def restage_settings(_build_id, []), do: nil

  def restage_settings(build_id, ops) when is_list(ops) do
    draft =
      (get(build_id) || @empty)
      |> Map.put("settings", ops)
      |> touch()

    Sandbox.Store.put_quiet(build_id, @store_key, draft)
    draft
  end

  # Accumulate the surfaces this session's evolves touched. Kept even across
  # undo (conservative, mirroring has_evolve): an undo restores the AST
  # snapshot, not certainty about which surface rows the session's output
  # references — clearing one extra surface's _c* seeds is harmless (they
  # reseed from the AST on the next mount), missing one shows stale text.
  defp mark_audience(draft, "evolve", audience)
       when audience in ["internal", "external"] do
    Map.update(draft, "audiences", [audience], fn list ->
      Enum.uniq((List.wrap(list) |> Enum.filter(&is_binary/1)) ++ [audience])
    end)
  end

  defp mark_audience(draft, _kind, _audience), do: draft

  @doc """
  The audience surfaces this draft's evolves targeted, most recent last.
  ["internal"] when none were recorded (pre-tracking drafts, node-op-only
  sessions) — the pre-surface-aware behavior.
  """
  def evolved_audiences(nil), do: ["internal"]

  def evolved_audiences(draft) do
    case Map.get(draft, "audiences") do
      list when is_list(list) and list != [] -> Enum.filter(list, &is_binary/1)
      _ -> ["internal"]
    end
  end

  @doc """
  Append the user's evolve prompt to the session log — the queryable record
  behind the published version row (see publish_prompt/1). Bounded; quiet
  write like every other draft mutation.
  """
  def append_prompt(build_id, prompt) when is_binary(prompt) do
    trimmed = String.trim(prompt)

    if trimmed != "" do
      case get(build_id) do
        nil ->
          :ok

        draft ->
          prompts =
            ((Map.get(draft, "prompts") || []) ++ [String.slice(trimmed, 0, 500)])
            |> Enum.take(-20)

          Sandbox.Store.put_quiet(
            build_id,
            @store_key,
            touch(Map.put(draft, "prompts", prompts))
          )

          :ok
      end
    else
      :ok
    end
  end

  def append_prompt(_build_id, _prompt), do: :ok

  @doc """
  The prompt to record on the shipped version row: the session's actual
  evolve prompts joined, falling back to a generic "Saved edits" when the
  session had none (node ops / inline edits only). Fixes the telemetry hole
  where every draft-session edit shipped as one literal string and the
  user's words were discarded.

  This string is USER-FACING — it is the label on version-history tiles.
  Rows written before the Publish→Save copy change still read "Published
  edits"; they are historical data and are deliberately not rewritten.
  """
  def publish_prompt(nil), do: "Saved edits"

  def publish_prompt(draft) do
    case Map.get(draft, "prompts") do
      prompts when is_list(prompts) and prompts != [] ->
        prompts
        |> Enum.filter(&is_binary/1)
        |> Enum.join(" | ")
        |> String.slice(0, 1000)

      _ ->
        "Saved edits"
    end
  end

  # QUICK-PUBLISH eligibility: once an AI evolve has EVER staged into this
  # session, the draft keeps the full publish treatment (async job, smoke
  # fix_code loop, "updating…" timer) even if the evolve step is later undone
  # — conservative on purpose: an undo restores the AST snapshot, not
  # certainty about what else the session's model output touched.
  defp mark_evolve(draft, "evolve"), do: Map.put(draft, "has_evolve", true)
  defp mark_evolve(draft, _kind), do: draft

  @doc """
  True when an AI evolve has staged into this session. Publishes of drafts
  WITHOUT one (node ops, version picks, inline edits only) may take the
  synchronous quick path — their diffs are platform-authored and valid by
  construction.
  """
  def evolve_staged?(nil), do: false
  def evolve_staged?(draft), do: Map.get(draft, "has_evolve") == true

  defp maybe_prune_content_overrides(draft, false), do: draft

  defp maybe_prune_content_overrides(draft, true) do
    Map.update(draft, "state_overrides", %{}, fn overrides ->
      overrides
      |> Enum.reject(fn {k, _} -> is_binary(k) and String.starts_with?(k, "_c") end)
      |> Map.new()
    end)
  end

  @doc """
  Replace the staged AST IN PLACE — no undo step, no touch. For the platform
  bringing a step the owner just took into line with the event's facts
  (TIME-SHAPE-PLAN §2: an undo that brought back a vote the event no longer
  owes). It is part of the step, not a step of its own, so undoing again goes
  where the owner expects. Returns the draft, or nil when there is none.
  """
  def reconcile_ast(build_id, ast_json) when is_binary(ast_json) do
    case get(build_id) do
      nil ->
        nil

      draft ->
        draft = Map.put(draft, "ast", ast_json)
        Sandbox.Store.put_quiet(build_id, @store_key, draft)
        draft
    end
  end

  @doc "Stage an inline owner write (the draft twin of update_owner_field)."
  def put_override(build_id, key, value) when is_binary(key) do
    draft =
      (get(build_id) || @empty)
      |> push_undo(build_id, "inline")
      |> Map.update("state_overrides", %{key => value}, &Map.put(&1, key, value))
      |> touch()

    Sandbox.Store.put_quiet(build_id, @store_key, draft)
    draft
  end

  @doc """
  Stage a word the PLATFORM put on the page while this session was open – an
  automation's edit (`Autogenesis.AutomationEdit`). Like `reconcile_ast/2` it
  is no step of the owner's: no undo entry, no touch, and nothing when there
  is no draft. Returns the draft, or nil.
  """
  def put_platform_override(build_id, key, value) when is_binary(key) do
    case get(build_id) do
      nil ->
        nil

      draft ->
        draft = Map.update(draft, "state_overrides", %{key => value}, &Map.put(&1 || %{}, key, value))
        Sandbox.Store.put_quiet(build_id, @store_key, draft)
        draft
    end
  end

  # ====================================================================
  # SESSION UNDO / REDO — a step per draft mutation, snapshot-based.
  #
  # Every mutation pushes the PRE-mutation {ast, state_overrides} (plus the
  # mutation's kind) onto "undo" and clears "redo", so undo restores the
  # exact prior session state — including back to pristine (ast nil,
  # overrides empty → has_changes false) before the first change. Snapshots
  # are whole ASTs, capped at @max_undo, and the stacks die with the draft
  # at publish/discard.
  #
  # SLOT ROWS: each snapshot lives in its OWN store row ("draft_snap:<n>");
  # the draft row's "undo"/"redo" lists carry only %{"slot", "kind"}
  # metadata. Without this, every mutation rewrote a single row dragging
  # every snapshot (~10 ASTs — megabytes per edit op). Slot invariants:
  #   • @snap_slots (24) fixed keys, allocated by exclusion against every
  #     slot currently referenced by either stack.
  #   • Max live references when allocating: 10 undo + 10 redo → a free
  #     slot always exists (24 > 21). A dropped/popped entry's slot simply
  #     stops being referenced and gets overwritten on reuse — no deletes.
  #   • Never reuse-by-sequence: an entry can outlive arbitrarily many
  #     writes (undo/redo ping-pong never pops the stack bottoms), so only
  #     exclusion-based allocation is safe.
  #
  # LEGACY: entries written before slot rows carried the snapshot inline
  # (%{"ast", "state_overrides", "kind"}); read_snapshot restores those too,
  # so in-flight drafts survive the deploy.
  # ====================================================================

  @max_undo 10
  @snap_slots 24

  def can_undo?(nil), do: false
  def can_undo?(draft), do: (Map.get(draft, "undo") || []) != []

  def can_redo?(nil), do: false
  def can_redo?(draft), do: (Map.get(draft, "redo") || []) != []

  @doc """
  Step the session back one mutation. Returns {:ok, new_draft, undone_kind}
  or :error when there's nothing to undo.
  """
  def undo(build_id) do
    draft = get(build_id)

    with [entry | rest] <- draft && Map.get(draft, "undo"),
         %{} = snap <- read_snapshot(build_id, entry) do
      kind = Map.get(entry, "kind") || "edit"

      # The CURRENT session state becomes the redo point — its own slot row.
      redo_entry = %{"slot" => write_snapshot(build_id, draft), "kind" => kind}
      redo = [redo_entry | Map.get(draft, "redo") || []] |> Enum.take(@max_undo)

      new_draft =
        draft
        |> restore(snap)
        |> Map.put("undo", rest)
        |> Map.put("redo", redo)
        |> touch()

      Sandbox.Store.put_quiet(build_id, @store_key, new_draft)
      {:ok, new_draft, kind}
    else
      _ -> :error
    end
  end

  @doc "Step forward again. Returns {:ok, new_draft, redone_kind} or :error."
  def redo(build_id) do
    draft = get(build_id)

    with [entry | rest] <- draft && Map.get(draft, "redo"),
         %{} = snap <- read_snapshot(build_id, entry) do
      kind = Map.get(entry, "kind") || "edit"

      undo_entry = %{"slot" => write_snapshot(build_id, draft), "kind" => kind}
      undo = [undo_entry | Map.get(draft, "undo") || []] |> Enum.take(@max_undo)

      new_draft =
        draft
        |> restore(snap)
        |> Map.put("undo", undo)
        |> Map.put("redo", rest)
        |> touch()

      Sandbox.Store.put_quiet(build_id, @store_key, new_draft)
      {:ok, new_draft, kind}
    else
      _ -> :error
    end
  end

  defp snapshot(draft) do
    %{
      "ast" => Map.get(draft, "ast"),
      "state_overrides" => Map.get(draft, "state_overrides") || %{},
      # TIME-SHAPE-PLAN §1: staged facts are a step like any other.
      "facts" => facts(draft),
      "facts_page_rebuilt" => facts_page_rebuilt?(draft),
      # The staged artwork is a step too.
      "look" => look(draft),
      # ONE-PANEL-PLAN §4: and the staged settings calls.
      "settings" => settings(draft),
      # And the rows the host changed with Edit list.
      "list_ops" => list_ops(draft)
    }
  end

  # A snapshot written before facts were staged restores to none staged.
  defp restore(draft, snap) do
    draft
    |> Map.put("ast", Map.get(snap, "ast"))
    |> Map.put("state_overrides", Map.get(snap, "state_overrides") || %{})
    |> Map.put("facts", facts(snap))
    |> Map.put("facts_page_rebuilt", facts_page_rebuilt?(snap))
    |> Map.put("look", look(snap))
    |> Map.put("settings", settings(snap))
    |> Map.put("list_ops", list_ops(snap))
  end

  defp push_undo(draft, build_id, kind, ask \\ nil) do
    entry = %{"slot" => write_snapshot(build_id, draft), "kind" => kind}
    entry = if is_binary(ask) and ask != "", do: Map.put(entry, "ask", ask), else: entry
    undo = [entry | Map.get(draft, "undo") || []] |> Enum.take(@max_undo)

    draft
    |> Map.put("undo", undo)
    |> Map.put("redo", [])
  end

  defp snap_key(slot), do: "draft_snap:#{slot}"

  # Persist the draft's current {ast, overrides} into a free slot row and
  # return the slot. Allocation excludes every slot referenced by EITHER
  # stack at call time — dropping references later only frees slots, so an
  # allocated slot can never collide with a live one.
  defp write_snapshot(build_id, draft) do
    used =
      ((Map.get(draft, "undo") || []) ++ (Map.get(draft, "redo") || []))
      |> Enum.map(&Map.get(&1, "slot"))
      |> Enum.filter(&is_integer/1)
      |> MapSet.new()

    slot = Enum.find(0..(@snap_slots - 1), &(not MapSet.member?(used, &1)))
    Sandbox.Store.put_quiet(build_id, snap_key(slot), snapshot(draft))
    slot
  end

  # Slot entry → read its row; legacy inline entry → it IS the snapshot.
  defp read_snapshot(build_id, %{"slot" => slot}) when is_integer(slot) do
    case Sandbox.Store.get_raw(build_id, snap_key(slot)) do
      %{} = snap -> snap
      _ -> nil
    end
  end

  defp read_snapshot(_build_id, %{"state_overrides" => _} = legacy), do: legacy
  defp read_snapshot(_build_id, _), do: nil

  @doc """
  End the session, dropping anything staged. Snapshot slot rows become
  unreferenced (bounded at 24 fixed keys per build) and are overwritten by
  the next session — no cleanup pass needed.
  """
  def clear(build_id) do
    Sandbox.Store.put_quiet(build_id, @store_key, %{"active" => false})
    :ok
  end

  @doc """
  The owner's view of the draft over a (shared) state map: the draft's words,
  then its inline edits.

  Once an AI edit has staged into the session, the draft's tree carries the
  page's words under RENUMBERED `_cN` keys – the edit folds the live words in
  and hoists the whole tree afresh, which is why publishing clears the live
  `_c*` values (`Builds.fold_draft_overrides/4`) and a draft evolve prunes the
  `_c*` overrides. The view has to read them the same way, or the live value
  for a reused number wins: WALK-LOG journey 7, a guestbook added in edit mode
  drew under the bring list's "Host tools" heading until it was saved.
  """
  def overlay_state(state, nil), do: state

  def overlay_state(state, draft) when is_map(state) and is_map(draft) do
    state
    |> evolved_words(draft)
    |> Map.merge(Map.get(draft, "state_overrides") || %{})
    |> apply_list_ops(list_ops(draft))
  end

  def overlay_state(state, _), do: state

  defp evolved_words(state, draft) do
    with true <- evolve_staged?(draft),
         json when is_binary(json) <- ast_json(draft),
         {:ok, %{"state" => declared}} when is_map(declared) <- Jason.decode(json) do
      state
      |> Enum.reject(fn {k, _} -> content_key?(k) end)
      |> Map.new()
      |> Map.merge(Map.filter(declared, fn {k, _} -> content_key?(k) end))
    else
      _ -> state
    end
  end

  defp content_key?(k), do: is_binary(k) and String.starts_with?(k, "_c")

  @doc "The staged AST JSON string, or nil."
  def ast_json(nil), do: nil
  def ast_json(draft), do: Map.get(draft, "ast")

  @doc "Join/get_state payload fragment for the owner's client."
  def status(build_id) do
    draft = get(build_id)
    %{
      "active" => draft != nil,
      "has_changes" => has_changes?(draft),
      "has_facts" => map_size(facts(draft)) > 0 or settings(draft) != []
    }
  end

  # ====================================================================
  # ROWS — Edit list inside Make it yours (WALK-LOG Journeys 37–38).
  #
  # A schedule or a seating plan added by hand arrived empty, and the one way
  # to fill it (Edit list) was hidden in Make it yours because its writes went
  # live. Rows the host changes there now wait for Save like everything else
  # guests see: each change is kept as ONE ROW OP (add with its id already
  # chosen, change, remove) – never the whole list – laid over the live rows
  # for the host's own view, and replayed row by row on Save. A guest who
  # ticks an item or takes a slot meanwhile keeps it: the op touches only the
  # row the host touched. Discard drops them.
  # ====================================================================

  @doc "The staged row ops, oldest first."
  def list_ops(nil), do: []

  def list_ops(draft) when is_map(draft) do
    case Map.get(draft, "list_ops") do
      l when is_list(l) -> l
      _ -> []
    end
  end

  def list_ops(_), do: []

  @doc "Stage one row op (a `HostEditors` plan, string-keyed). One undo step."
  def put_list_op(build_id, %{} = op) do
    draft =
      (get(build_id) || @empty)
      |> push_undo(build_id, "rows")
      |> Map.update("list_ops", [op], &(List.wrap(&1) ++ [op]))
      |> touch()

    Sandbox.Store.put_quiet(build_id, @store_key, draft)
    draft
  end

  @doc "Forget the staged row ops (they have been written)."
  def drop_list_ops(build_id) do
    case get(build_id) do
      nil -> :ok
      draft -> Sandbox.Store.put_quiet(build_id, @store_key, Map.delete(draft, "list_ops"))
    end

    :ok
  end

  @doc "A stored op back as the `HostEditors` plan it was made from."
  def op_plan(%{} = op) do
    %{
      key: op["key"],
      op: op["op"],
      scalar: op["scalar"] == true,
      collection: op["collection"] == true,
      fields: op["fields"] || %{},
      target: op["target"],
      defaults: op["defaults"] || %{},
      row_id: op["row_id"]
    }
  end

  @doc "A plan as a stored op (string keys, JSON-safe)."
  def plan_op(plan) do
    %{
      "key" => plan.key,
      "op" => plan.op,
      "scalar" => plan.scalar,
      "collection" => plan.collection,
      "fields" => plan.fields,
      "target" => plan.target,
      "defaults" => plan.defaults,
      "row_id" => Map.get(plan, :row_id)
    }
  end

  # The host's view: each op over the list as it stands. An op whose row is
  # gone (a guest's change cannot remove a host row, but a racing host edit
  # can) is skipped rather than failing the whole view.
  defp apply_list_ops(state, []), do: state

  defp apply_list_ops(state, ops) do
    Enum.reduce(ops, state, fn op, acc ->
      plan = op_plan(op)
      list = if is_list(Map.get(acc, plan.key)), do: Map.get(acc, plan.key), else: []

      case Autogenesis.HostEditors.apply_to_list(list, plan) do
        {:ok, next} -> Map.put(acc, plan.key, next)
        _ -> acc
      end
    end)
  rescue
    _ -> state
  end

  # ====================================================================
  # NODE OPS — quick delete / sibling reorder from Edit Mode.
  #
  # The client addresses a BLOCK (a direct child of Page/Band) by its JSON
  # path from the AST root plus the node's declared type. The path grammar is
  # deliberately strict — ["ui"|"screens",<name>] then repeating
  # ["children",<index>] — so a crafted path can only ever reach UI children
  # arrays, never "actions"/"state"/"triggers". The type acts as a fingerprint:
  # if the client's tree drifted from the draft (a racing evolve), the types
  # won't match and the op is refused instead of hitting the wrong sibling.
  #
  # Deleting removes a REFERENCE SOURCE (its action/state wiring becomes dead
  # weight, which is harmless and garbage-collected by the next evolve's LLM
  # pass); reordering swaps siblings and changes no references at all. Both
  # are therefore structurally safe, and both stage into the draft — fully
  # previewable, discardable, and smoke-checked at publish.
  # ====================================================================

  # A TabView edge has four address segments. Allow the same 200 nested
  # components as AstWalker, plus a fork and a screen at the document root.
  @max_path_len 804
  @node_ops ~w(delete move_up move_down set_style)
  # "insert" has its own clause below: it addresses a SLOT (parent children
  # array + index), not an existing node, so the type/nid fingerprints don't
  # apply — the race guard is the sibling above (props["after_nid"]).
  #
  # "move_node" has its own clause too: it is the only op that addresses TWO
  # places at once (the node, and the slot it lands in), so it carries both
  # fingerprint families — the source's type/nid, and the destination's
  # after_nid.

  # DESTINATION HOSTS (drag-and-drop): the closed set of node types that may
  # RECEIVE a dragged block into an empty children slot. A container that
  # already holds children is self-evidently a host — the renderer is
  # currently painting children there — so the whitelist only has to answer
  # the empty-container case, where there is no evidence in the tree and a
  # crafted path could otherwise fabricate a children array on a leaf.
  #
  # TabView, SplitView and Match have named slots checked by NodeLocation.
  @host_types ~w(Page Band Section Container Card Grid Flex HeroCard Accordion
                 PageHeader ProfileHeader Modal Toolbar StickyBar Drawer
                 Sidebar Carousel)

  # PER-NODE STYLE (Edit Mode "restyle any component"): the closed set of
  # writable style props and their legal values. "accent" is a hex the
  # renderer applies as a node-scoped brand override (the whole subtree
  # re-derives from it); the rest are existing renderer tokens. A value of
  # "" (or null) CLEARS the prop back to the inherited default. Anything
  # outside this table is dropped — users get full aesthetic freedom, but
  # only ever in the renderer's vocabulary.
  @space_scale ~w(none xtight tight snug normal relaxed loose xloose section)

  @style_props %{
    "accent" => :hex,
    "accent2" => :hex,
    # Owner visibility override: hide a block for every viewer without
    # deleting it (ghosted for the owner in Edit Mode). true or "" (clear).
    "hidden" => :bool,
    # OCCASION-PLAN §1: WHAT a top-level Section is about. Same shape as
    # `phase` and the same reason it is here — the platform infers a reading
    # from the section's contents, and this is the host correcting it. Read
    # from `SectionRole.roles/0` rather than retyped, so the style sheet and
    # the reader cannot list different roles.
    "role" => Autogenesis.SectionRole.roles(),
    "tone" => ~w(accent success warning danger info neutral muted),
    "background" => ~w(surface alt inset accent accent-soft none),
    "variant" => ~w(elevated outlined ghost inset accent gradient tile bordered glass surface),
    # Typography (model vocabulary, so these ride evolves like tone/variant):
    "size" => ~w(sm md lg xl),
    "level" => {:int, 1, 4},
    # A SlotBoard's per-person limit (MANUAL-LIFECYCLE-AUDIT F31): how many
    # slots one person may hold. "" clears it back to no limit, the default.
    # Enforced where a slot is taken (`ActionExecutor`, `Claims.board_specs/1`).
    "per_person" => {:int, 1, 20},
    # A Section's title (owner, Sep 30 2026): the same four type steps, md
    # (the absent default) one step below the page title.
    "treatment" => ~w(plain paper accent),
    "title_size" => ~w(sm md lg xl),
    # PER-TEXT FONT (owner, Sep 20 2026) — the host's door onto the same prop
    # the model writes. It belongs in this table for the reason `accent` does:
    # a per-node colour override was already here, and a face is the same kind
    # of thing said about type instead of about colour.
    #
    # THE ONLY OPEN VALUE IN THE TABLE. Every other prop here is a closed
    # renderer vocabulary, which is what lets the comment above promise
    # "aesthetic freedom, but only ever in the renderer's vocabulary". A font
    # cannot be closed and still be the thing that makes a page feel like the
    # host's, so it is admitted by SHAPE instead: `:family` takes any Google
    # Fonts family name and refuses anything that is not one. "" clears it back
    # to the page's own font, through the shared clause above.
    "font" => :family,
    # LAYOUT STRUCTURE (Edit Mode tranche 2) — closed renderer vocabulary
    # only, so owners get real structural control (columns, ordering axis
    # props, grid spans, density) while the platform keeps owning every
    # pixel. All values are existing renderer enums / clamped ints; the
    # style sheet is the only writer.
    "columns" => {:int, 1, 4},
    "mobile_columns" => {:int, 1, 2},
    # Per-child width inside a Grid (the renderer already reads "span").
    "span" => {:int, 1, 4},
    "direction" => ~w(row column),
    "justify" => ~w(start center end between around evenly),
    "align" => ~w(start center end stretch),
    "gap" => @space_scale,
    "spacing" => @space_scale,
    "padding" => @space_scale,
    "aspect" => ~w(square video wide widescreen landscape portrait tall story ultrawide),
    "full_width" => :bool,
    # SIZE AND LOOK, BOTH DOORS (owner, Sep 22 2026). Each of these was a prop
    # the model could write and the host could not reach, which broke the rule
    # that anything the platform can express, either door can author.
    #
    #   width / align — a picture as a SHARE of the column, and where a
    #     narrower one sits. Named steps, never pixels: a size in pixels looks
    #     right on the host's screen and wrong on every other one.
    #   fit / radius — how a picture fills its frame, and its corners.
    #   weight / display — a Text's weight; a Heading's big display face.
    #   height — a HeroCard's or a Map's box, clamped to what a device can
    #     carry. The style sheet offers four steps; the clamp is the backstop.
    #   scrim — how much a HeroCard darkens its picture under the words.
    #   pad_x / pad_y — the space inside a banner (Band). The edit lane has
    #     listed them for months and this table dropped them, so every "give
    #     the banner more room" landed as nothing.
    #
    # Several names mean different things on different blocks ("size" is a
    # type step on a Text and a space step on a Spacer; "align" is text
    # alignment on a Heading and placement on a Button). For those, the
    # BLOCK's own value set in the component catalog wins — see
    # `style_spec/2` — and the entries here are the fallback for a block the
    # catalog says nothing about.
    "width" => ~w(small medium large full),
    "fit" => ~w(cover contain),
    "radius" => ~w(none small large full),
    "weight" => ~w(medium semibold bold),
    "display" => :bool,
    "height" => {:int, 120, 600},
    "scrim" => {:num, 0.0, 0.9},
    "pad_x" => @space_scale,
    "pad_y" => @space_scale,
    # COVER-PLAN §1: what is behind the opening banner's words under a cover –
    # the page background ("page", the default) or its own fill ("own").
    "fill" => ~w(page own),
    # COVER-PLAN §4: where the opening banner's cover sits (top | left |
    # right | card | over | none) and how big it is (small | medium | large |
    # full). "over" draws the words on the picture (Journey 17). Absent =
    # Auto; "" clears back to it.
    "cover_layout" => ~w(top left right card over none),
    "cover_size" => ~w(small medium large full),
    # PHASE-PLAN §4 — SUB-FEATURE SWITCHES. These are not presentation: they
    # decide what a platform-backed block ASKS and SHOWS, so they carry a
    # third state the props above do not have. `false` is a DECLARATION
    # ("stop asking about food"), not an absence — deleting the key would
    # mean "ask about everything", the opposite of what the host chose. Hence
    # {:switch, allowed}: `false` is stored, and only "" / nil clears back to
    # the component's default.
    #
    # They live here because there must be ONE writer. Until now Mimi could
    # set them through `Shape.splice`'s own put_in_path — no path grammar, no
    # type fingerprint, no nid race guard and no value check — while the host
    # could not set them at all. Both halves of that were wrong.
    "needs" => {:switch, [true, false, "dietary", "access"]},
    "transport" => {:switch, [true, false]},
    "plus_ones" => {:switch, [true, false]},
    "show_list" => {:switch, [true, false]},
    "show_place" => {:switch, [true, false]},
    "show_countdown" => {:switch, [true, false]},
    # TOURNAMENT-AND-MONEY-RULINGS §2: who records a Bracket's winners.
    "recorded_by" => {:switch, Autogenesis.BracketGate.modes()},
    # TEAMS: an Rsvp's team size (false = no teams), and a Bracket drawing
    # the going answers.
    "teams" => {:switch, [false | Autogenesis.Guests.team_sizes()]},
    "from_rsvp" => {:switch, [true, false]},
    # MULTIDAY-PLAN §4: "Which days?" on a several-day event's RSVP, and the
    # host's own words for that heading (the only words on the step the
    # platform wrote, so the host has to be able to change them). A short
    # text kind: trimmed, capped, "" clears back to "Which days?".
    "days" => {:switch, [true, false]},
    "days_label" => {:text, 60},
    # EVENT-PAGE-PLAN §3: the RSVP's look – the full card, or "compact" (the
    # buttons and one line, for an RSVP inside the opening banner). The
    # host's door onto the prop the model and the shells write.
    "layout" => ~w(full compact),
    # COMPONENT-CONTRACT-PLAN §4: a platform part's look, by name – the
    # successor to "layout". The part's own set in the catalog wins (see
    # `style_spec/2`), so the host taps exactly the presets the model is
    # taught. Every part in the table has its own set; this entry only
    # admits the key (a block that is not a part takes no preset).
    "preset" => Autogenesis.ComponentReference.presets_for("Rsvp"),
    # UX-AUDIT-4 M6: an Image's `alt` – what a screen reader says for the
    # picture – from the host's "Describe this picture" box. The renderer
    # derives words for every picture on its own (the image search's query,
    # the list row's title, the section's own words); this is the host
    # overruling them. The same short text kind: trimmed, capped, and ""
    # clears it back to the derived words.
    "alt" => {:text, 150},
    # Who sees who did it, on a QABox (anonymous | hosts | everyone), a
    # StickerWall (hosts | everyone) or a block showing a people list –
    # DatePoll, AvailabilityGrid, List, Table, Leaderboard (guest_list |
    # hosts | everyone). Autogenesis.GuestNames reads it at egress and reads
    # a value a block does not take as the nearest one that shows no more.
    # "" clears back to the block's default.
    "identity" => Autogenesis.GuestNames.style_levels(),
    # ASKS-PLAN §1: the host's own questions. The only structured value in
    # this table, and it earns that by being the thing the host most needs
    # to edit without a regeneration. Validated by the same normalizer the
    # runtime reads through, so what a set_style stores is exactly what the
    # RSVP will ask.
    "asks" => :asks,
    # DECORATE-PLAN: the host's stickers, photos and words pinned to a
    # top-level block (`Autogenesis.Decor`). "decor" is the whole list – the
    # host's sheet, which knows every id; "decor_add" and "decor_remove" are
    # Mimi's, who cannot see the page: she adds at a named spot and removes
    # by what it is. Every one is normalized, so nothing unvalidated lands.
    "decor" => :decor,
    "decor_add" => :decor_add,
    "decor_remove" => :decor_remove,
    # THE HOST GETS THE OPTION (owner, Oct 10 2026: the platform picks only
    # the default). Every prop below was one the model could write and the
    # host could not reach by hand.
    #
    # A block's own WORDS – a title the block draws, a button's words, what
    # it says when empty or closed. Tapped in place in edit mode when the
    # host can see them, else from the block's settings; "" clears back to
    # the block's own words. The same short text kind as days_label.
    "title" => {:text, 80},
    "subtitle" => {:text, 160},
    "eyebrow" => {:text, 40},
    "label" => {:text, 60},
    "cta_label" => {:text, 40},
    "note_label" => {:text, 80},
    "submit_label" => {:text, 40},
    "total_label" => {:text, 40},
    "open_label" => {:text, 40},
    "closed_label" => {:text, 40},
    "closed_message" => {:text, 160},
    "book_label" => {:text, 30},
    "release_label" => {:text, 30},
    # What a block says when it has nothing yet: {title, subtitle}, merged
    # over what is there.
    "empty" => :empty_words,
    # The RSVP's answers: Going always, Maybe and Can't the host's to drop.
    "options" => :rsvp_options,
    # What a full event offers: the waiting list (the default) or nothing.
    "when_full" => ~w(waitlist closed),
    # A slot board: which view guests get ("" = automatic), and whether only
    # people who said Going may book.
    "mode" => ~w(book manage),
    "going_only" => {:switch, [true, false]},
    # A list people take things from: keep what somebody took when they
    # answer Can't (default: it goes back on the list).
    "keep_on_no" => {:switch, [true, false]},
    # A shop's cart: how few left before the host's desk says it's running
    # low (default 3, `Autogenesis.Stock`).
    "low_at" => {:int, 1, 50},
    # How many entries a guestbook or a reviews block shows.
    "limit" => {:int, 1, 200},
    # A status board: who moves things along, and whether it shows counts.
    "advance_visible_to" => ~w(owner members all),
    "show_counts" => {:switch, [true, false]},
    # A list or a table: a search box, rows per page, the order and the
    # groups. Pure view props the renderer already reads.
    "searchable" => {:switch, [true, false]},
    "paginate" => {:int, 3, 100},
    "sort" => :sort_spec,
    "group_by" => :field_name,
    # A schedule: the hour its day begins, for a night that runs past
    # midnight (the renderer's own 0–12).
    "day_starts_at" => {:int, 0, 12},
    # A leaderboard: its scores as plain numbers or the event's money.
    "value_format" => ~w(number currency)
  }

  @doc """
  The closed set of props a `set_style` may write (PHASE-PLAN §4). Exposed so
  the other two actors' allowlists can be asserted against it rather than
  hand-copied and left to drift.
  """
  def style_props, do: Map.keys(@style_props)

  # The props whose legal values depend on the BLOCK (see the table's note).
  @typed_style_props ~w(size align variant fit radius width preset)

  # The value spec for one prop on one block type: the catalog's own closed
  # set for that type when it declares one, else the table's entry. One
  # source — the same sets the model is taught and PropEnumRepair enforces —
  # so a value the host may tap and a value the model may write cannot drift.
  #
  # A preset belongs to a platform part and to nothing else (COMPONENT-
  # CONTRACT-PLAN §5): each part's own set, and no fallback – a "preset" on a
  # Text would be a prop nothing reads.
  defp style_spec(type, "preset") when is_binary(type),
    do: Autogenesis.ComponentReference.presets_for(type) |> then(&if(&1 == [], do: nil, else: &1))

  # Three names mean something else on other blocks – a DatePoll's `options`
  # are its dates, a DatePicker's `mode` is date | time, a Leaderboard's
  # `sort` is a word – so these specs hold only where the host sets them.
  defp style_spec("Agenda", "tone"), do: :field_name
  defp style_spec("Agenda", "tone_map"), do: :row_tones
  defp style_spec(type, "options") when type != "Rsvp", do: nil
  defp style_spec(type, "mode") when type != "SlotBoard", do: nil
  defp style_spec(type, "sort") when type not in ["List", "Table"], do: nil
  defp style_spec(type, "value_format") when type != "Leaderboard", do: nil

  defp style_spec(type, k) do
    typed =
      if k in @typed_style_props and is_binary(type),
        do: get_in(Autogenesis.ComponentReference.prop_enums(), [type, k])

    if is_list(typed) and Map.has_key?(@style_props, k), do: typed, else: Map.get(@style_props, k)
  end

  @doc """
  Apply a node op to a decoded AST. Returns {:ok, new_ast} or {:error, reason}.

  `props` carries the per-op extras: the style table for "set_style"
  (validated against @style_props), `after_nid` for "insert", and `to` +
  `after_nid` for "move_node". Every op accepts an optional `nid` race guard.

  PHASE-PLAN §4: this is the ONE writer for a prop change, whoever is asking.
  The host's tap, the structural-edit lane and the manager's tidy all arrive
  here, so the path grammar, the type fingerprint, the nid guard and the
  closed value table apply to all three by construction rather than by three
  separate authors remembering to.
  """
  def apply_node_op(ast, op, path, expected_type, props \\ nil, opts \\ [])

  def apply_node_op(ast, "move_node", path, type, %{"to" => to} = props, opts)
      when is_map(ast) and is_list(path) and is_list(to) and length(path) <= @max_path_len and length(to) <= @max_path_len do
    # Dropping a child beside a single-node ancestor changes the ancestor's
    # address. Follow the original child into the new list before removing it.
    anchor = Enum.drop(to, -1)
    {with_landing, landing} = prepare_insertion(ast, to)

    source =
      if with_landing != ast and List.starts_with?(path, anchor) do
        List.replace_at(landing, -1, 0) ++ Enum.drop(path, length(anchor))
      else
        path
      end

    if descendant_slot?(landing, source) do
      {:error, :bad_path}
    else
      {prepared, source} = prepare_single_source(with_landing, source)

      with {:ok, result} <- write_node_op(prepared, "move_node", source, type, Map.put(props, "to", landing), opts) do
        {:ok, if(result == prepared, do: ast, else: result)}
      end
    end
  end

  def apply_node_op(ast, op, path, type, props, opts) when is_map(ast) and is_list(path) and length(path) <= @max_path_len do
    {ast, path} =
      cond do
        op == "insert" -> prepare_insertion(ast, path)
        op == "delete" or (op == "to_page" and is_map(props) and props["copy"] != true) -> prepare_single_source(ast, path)
        true -> {ast, path}
      end

    write_node_op(ast, op, path, type, props, opts)
  end

  def apply_node_op(_, _, _, _, _, _), do: {:error, :bad_path}

  @doc "Sibling insertion address and resulting node address for an existing block."
  def insertion_paths(ast, anchor, position) when is_list(anchor) and position in ["before", "after"] do
    i = if position == "after", do: 1, else: 0

    case Autogenesis.Builds.NodeLocation.at(ast, anchor) do
      {:indexed, _} ->
        path = List.update_at(anchor, -1, &(&1 + i))
        {:ok, path, path}

      {:branch, _} ->
        {:ok, anchor ++ [i], anchor ++ [i]}

      {:single, _} ->
        {:ok, anchor ++ [i], anchor ++ ["children", i]}

      _ ->
        {:error, :bad_path}
    end
  end

  def insertion_paths(_, _, _), do: {:error, :bad_path}

  @doc "Place a materialized UI block using the same slot and race guards as the editor."
  def insert_materialized_node(ast, path, %{"type" => type} = node, guard)
      when is_binary(type) and is_map(ast) and is_list(path) do
    {ast, path} = prepare_insertion(ensure_after_screen(ast, path), path)

    with :ok <- validate_path_grammar(ast, path),
         {parent_path, [idx]} when is_integer(idx) and idx >= 0 <- Enum.split(path, -1),
         {:ok, parent} <- insert_parent(ast, parent_path),
         true <- idx <= length(parent) and after_nid_ok?(parent, idx, guard),
         true <- host_ok?(ast, parent_path, parent) and slot_ok?(ast, parent_path, node) do
      {:ok, ast |> ensure_slot_map(parent_path) |> put_in_path(parent_path, List.insert_at(parent, idx, node))}
    else
      _ -> {:error, "The insertion point has changed or cannot hold a section."}
    end
  end

  def insert_materialized_node(_, _, _, _), do: {:error, "Choose a block to insert."}

  defp prepare_single_source(ast, path) do
    if is_integer(List.last(path)), do: {ast, path}, else: make_siblings(ast, path, 0, path)
  end

  defp prepare_insertion(ast, path) do
    case Enum.reverse(path) do
      [0, "children", i, "tabs" | rest] when is_integer(i) and i >= 0 ->
        tab_path = Enum.reverse(rest) ++ ["tabs", i]

        case {Autogenesis.Builds.NodeLocation.at(ast, Enum.reverse(rest)), get_in_path(ast, tab_path)} do
          {{_, %{"type" => "TabView"}}, label} when is_binary(label) ->
            {put_in_path(ast, tab_path, %{"label" => label, "children" => []}), path}

          _ ->
            {ast, path}
        end

      [index | slot] when index in [0, 1] ->
        make_siblings(ast, Enum.reverse(slot), index, path)

      _ ->
        {ast, path}
    end
  end

  defp make_siblings(ast, slot, index, original) do
    case Autogenesis.Builds.NodeLocation.at(ast, slot) do
      {:branch, node} ->
        {put_in_path(ast, slot, [node]), slot ++ [index]}

      {:single, node} ->
        wrapper =
          Autogenesis.NodeIdentity.stamp_subtree(%{
            "type" => "Flex",
            "direction" => "column",
            "gap" => "none",
            "children" => [node]
          })

        {put_in_path(ast, slot, wrapper), slot ++ ["children", index]}

      _ ->
        {ast, original}
    end
  end

  # INSERT (Edit Mode "add component"): the client sends a TEMPLATE ID, never
  # node JSON — the server materializes the node from its own curated catalog
  # (Autogenesis.InsertTemplates: pre-stamped identity, content seeded into
  # fresh `_c*` state keys so it's tap-editable immediately) and splices it in
  # at the addressed slot. `path` = parent children array + insertion index
  # (0..len, len = append). Race guard: with no nid of its own to fingerprint,
  # `props["after_nid"]` pins the sibling the owner tapped "add below" on —
  # if the tree drifted under the client (a racing evolve), the sibling won't
  # match and the op is refused instead of landing in the wrong place.
  defp write_node_op(ast, "insert", path, template_id, props, opts)
      when is_map(ast) and is_list(path) and is_binary(template_id) do
    # COMPONENT-CONTRACT-PLAN §1: the first block added on the Memories tab of
    # an event with no Memories page yet starts it – an empty page named
    # "after" – so the add lands where the host is looking.
    with ast = ensure_after_screen(ast, path),
         :ok <- validate_path_grammar(ast, path),
         {parent_path, [idx]} when is_integer(idx) and idx >= 0 <- Enum.split(path, -1),
         {:ok, parent} <- insert_parent(ast, parent_path),
         true <- idx <= length(parent),
         true <- after_nid_ok?(parent, idx, props),
         {:ok, node, seeds, extras} <- Autogenesis.InsertTemplates.materialize_fragment(template_id, ast),
         lang = Keyword.get(opts, :language),
         seeds = Autogenesis.ScaffoldCopy.translate_seeds(seeds, lang),
         inputs = if(is_map(props), do: Map.get(props, "inputs", %{}), else: %{}),
         {:ok, seeds} <- Autogenesis.RecipeInputs.seed(template_id, node, seeds, inputs),
         true <- slot_ok?(ast, parent_path, node),
         true <- not second_place_vote?(ast, node),
         {:ok, with_extras} <- merge_fragment_extras(ast, extras, path) do
      # THE PLATFORM'S OWN WORDS, IN THE EVENT'S LANGUAGE (owner, Sep 20 2026).
      # Every other path that puts copy on a page runs through `CopyPass`,
      # which knows the event's language; this one materializes canned English
      # from the catalog and splices it in. On a Spanish event that is the last
      # place English still lands.
      #
      # A TABLE RATHER THAN A MODEL CALL, because this is a TAP: the block has
      # to appear, and these strings are the same on every event that uses the
      # block, so translating them per event pays repeatedly for one answer.
      # Before the splice, never after — a fragment that lands and then
      # re-words itself is the failure `CopyPass` exists to avoid.
      node = Autogenesis.ScaffoldCopy.translate(node, lang)

      new_ast =
        with_extras
        |> ensure_slot_map(parent_path)
        |> put_in_path(parent_path, List.insert_at(parent, idx, node))
        |> merge_state_seeds(seeds, path)
        |> keepsake_on_after(node, path)

      {:ok, new_ast}
    else
      {:error, :invalid_recipe_inputs} = error -> error
      _ -> {:error, :bad_path}
    end
  end

  # MOVE_NODE (Edit Mode drag-and-drop): relocate an existing node to any
  # legal slot in the document — including a DIFFERENT parent — as one op.
  #
  # Why a new verb rather than a run of move_up/move_down: those are index
  # SWAPS between siblings. A swap chain can express "drag this block three
  # places down" only at the cost of three round-trips, three draft snapshots
  # (against a ten-deep undo stack) and three full-AST pushes, and it cannot
  # express leaving the container at all. A drag is one gesture and the owner
  # expects one undo to put it back, so it is one op: a true splice —
  # remove, then insert, with the intervening siblings shifting.
  #
  #   path        = the node being moved (…, "children", i)
  #   props["to"] = the destination SLOT (…, "children", j), same grammar as
  #                 an insert: j may be 0..len, len meaning append
  #   props["nid"]       = source race guard (as every other node op)
  #   props["after_nid"] = destination race guard (as insert)
  #
  # Three refusals are specific to moving, and all three are structural
  # rather than advisory — a client bug or a crafted payload gets an error,
  # never a mangled tree:
  #
  #   1. Dropping a node INTO ITSELF (or into its own subtree) would orphan
  #      the branch into a cycle. `to` may not be prefixed by `path`.
  #   2. Dropping into a node that hosts no children — see @host_types.
  #   3. Index drift. Removing the source shifts every later index in the
  #      source's parent, so a destination expressed against the PRE-removal
  #      tree is wrong the moment the removal lands. `shift_for_removal/3`
  #      rewrites the destination into post-removal coordinates before the
  #      insert, which is what makes same-parent drags land where the owner
  #      dropped them instead of one slot late.
  #
  # Note what is NOT enforced here: whether the move leaves a binding dead
  # (dragging a row out of a List template strands its `$item` reads). That
  # is a semantic question, not a structural one, so it belongs to the
  # validator gate in the channel — this module stays a pure tree surgeon.
  defp write_node_op(ast, "move_node", path, expected_type, props, _opts)
      when is_map(ast) and is_list(path) and is_map(props) do
    to = props["to"]

    with :ok <- validate_path_grammar(ast, path),
         true <- is_list(to),
         :ok <- validate_path_grammar(ast, to),
         false <- descendant_slot?(to, path),
         {src_parent_path, [src_idx]} when is_integer(src_idx) <- Enum.split(path, -1),
         src_parent when is_list(src_parent) <- get_in_path(ast, src_parent_path),
         node when is_map(node) <- (if src_idx < length(src_parent), do: Enum.at(src_parent, src_idx)),
         true <- to_string(Map.get(node, "type")) == to_string(expected_type),
         true <- nid_ok?(node, props),
         {:ok, dst_parent} <- insert_parent(ast, Enum.drop(to, -1)),
         true <- host_ok?(ast, Enum.drop(to, -1), dst_parent),
         # A drag into a part's slot is held to what an insert there is.
         true <- slot_ok?(ast, Enum.drop(to, -1), node),
         [dst_idx] when is_integer(dst_idx) and dst_idx >= 0 <- Enum.take(to, -1),
         true <- dst_idx <= length(dst_parent),
         true <- after_nid_ok?(dst_parent, dst_idx, props) do
      # Remove first, then re-address the destination against the tree that
      # actually exists at insert time.
      pruned = put_in_path(ast, src_parent_path, List.delete_at(src_parent, src_idx))
      shifted = shift_for_removal(to, src_parent_path, src_idx)
      {shifted_parent_path, [shifted_idx]} = Enum.split(shifted, -1)

      case insert_parent(pruned, shifted_parent_path) do
        {:ok, landing} when shifted_idx <= length(landing) ->
          {:ok, put_in_path(pruned, shifted_parent_path, List.insert_at(landing, shifted_idx, node))}

        _ ->
          {:error, :bad_path}
      end
    else
      _ -> {:error, :bad_path}
    end
  end

  # TO_PAGE (owner, Sep 30 2026): a block MOVED or COPIED to the event's other
  # page – Plans ↔ Memories – as one op, so one undo puts it back.
  #
  #   path            = the block (type + nid fingerprinted as ever)
  #   props["page"]   = "before" (Plans) | "after" (Memories) – the OTHER one
  #   props["copy"]   = true: a second block; absent/false: the block moves
  #
  # It lands at the end of that page; the host drags it from there. A block
  # lives on one page (COMPONENT-CONTRACT-PLAN §1): a copy is a second block
  # that reads the same data – the event's state, lists and answers are
  # shared – and is edited on its own. So it gets fresh nids, and every
  # `$state._c*` word slot it binds gets a fresh key seeded with the words it
  # shows now (`opts[:overrides]`: the draft's unsaved inline edits), or the
  # two blocks' words would move together.
  #
  # Refused onto Memories: what only works before the event
  # (`EventPages.plans_only?/1` – the RSVP, the votes, the countdown).
  defp write_node_op(ast, "to_page", path, expected_type, props, opts)
      when is_map(ast) and is_list(path) and is_map(props) do
    page = props["page"]

    {prefix, rest} =
      case path do
        ["audiences", tier | rest] -> {["audiences", tier], rest}
        _ -> {[], path}
      end

    with :ok <- validate_path_grammar(ast, path),
         true <- page in ["before", "after"],
         ["screens" | _] <- rest,
         {kind, node} when kind in [:indexed, :branch, :single] <- Autogenesis.Builds.NodeLocation.at(ast, path),
         true <- to_string(Map.get(node, "type")) == to_string(expected_type),
         true <- nid_ok?(node, props),
         from when from in ["before", "after"] and from != page <- Autogenesis.EventPages.page_of_path(ast, path),
         :ok <- if(page == "after" and Autogenesis.EventPages.plans_only?(node), do: {:error, :plans_only}, else: :ok) do
      copy? = props["copy"] == true

      # Memories may not exist yet: the first block sent there starts it, as
      # the first block added on its tab does.
      ast = if page == "after", do: ensure_after_screen(ast, prefix ++ ["screens", "after", "children", 0]), else: ast
      surface = if prefix == [], do: ast, else: get_in_path(ast, prefix)

      with screen when is_binary(screen) <- Autogenesis.EventPages.screen_for(surface, page),
           root_path = prefix ++ ["screens", screen, "children"],
           kids when is_list(kids) <- get_in_path(ast, root_path) do
        if copy? do
          {copy, seeds} = copy_block(node, ast, surface, Keyword.get(opts, :overrides) || %{})

          {:ok,
           ast
           |> put_in_path(root_path, kids ++ [Autogenesis.NodeIdentity.stamp_subtree(copy)])
           |> merge_state_seeds(seeds, path)}
        else
          {src_parent_path, [src_idx]} = Enum.split(path, -1)
          pruned = put_in_path(ast, src_parent_path, List.delete_at(get_in_path(ast, src_parent_path), src_idx))
          {:ok, put_in_path(pruned, root_path, (get_in_path(pruned, root_path) || []) ++ [node])}
        end
      else
        _ -> {:error, :bad_path}
      end
    else
      {:error, :plans_only} -> {:error, :plans_only}
      _ -> {:error, :bad_path}
    end
  end

  # MOVE_DECOR (DECORATE-PLAN §2): a decoration dragged onto another block –
  # out of one block's "decor" and into another's as ONE op, so one undo puts
  # it back (two set_styles would be two).
  #
  #   path            = the block it leaves (type + nid fingerprinted as ever)
  #   props["id"]     = the decoration
  #   props["to"]     = the block it lands on; props["to_nid"] its race guard
  #   props["x"/"y"]  = where it sits there, as a share of that block's box
  #
  # Refused when the landing block is full (`Decor.max_per_block/0`): the
  # decoration stays where it was rather than vanishing.
  defp write_node_op(ast, "move_decor", path, expected_type, props, _opts)
      when is_map(ast) and is_list(path) and is_map(props) do
    to = props["to"]

    with :ok <- validate_path_grammar(ast, path),
         true <- is_list(to) and to != path,
         :ok <- validate_path_grammar(ast, to),
         src when is_map(src) <- get_in_path(ast, path),
         true <- to_string(Map.get(src, "type")) == to_string(expected_type),
         true <- nid_ok?(src, props),
         dst when is_map(dst) <- get_in_path(ast, to),
         true <- props["to_nid"] in [nil, ""] or Map.get(dst, "nid") == props["to_nid"],
         %{} = it <- Enum.find(List.wrap(src["decor"]), &(is_map(&1) and &1["id"] == props["id"])),
         landing = Autogenesis.Decor.add(Map.get(dst, "decor", []), [Map.merge(it, Map.take(props, ["x", "y"]))]),
         true <- Enum.any?(landing, &(&1["id"] == it["id"])) do
      left = Enum.reject(src["decor"], &(is_map(&1) and &1["id"] == it["id"]))
      src = if left == [], do: Map.delete(src, "decor"), else: Map.put(src, "decor", left)

      {:ok, ast |> put_in_path(path, src) |> put_in_path(to, Map.put(dst, "decor", landing))}
    else
      _ -> {:error, :bad_path}
    end
  end

  defp write_node_op(ast, "set_style", path, type, props, _opts) do
    with :ok <- validate_path_grammar(ast, path),
         {kind, %{"type" => ^type} = node} when kind != :root <- Autogenesis.Builds.NodeLocation.at(ast, path),
         true <- nid_ok?(node, props) do
      {:ok, put_in_path(ast, path, apply_style(node, props))}
    else
      _ -> {:error, :bad_path}
    end
  end

  defp write_node_op(ast, op, path, expected_type, props, _opts)
      when is_map(ast) and op in @node_ops and is_list(path) do
    with :ok <- validate_path_grammar(ast, path),
         {parent_path, [idx]} <- Enum.split(path, -1),
         parent when is_list(parent) <- get_in_path(ast, parent_path),
         node when is_map(node) <- (if idx < length(parent), do: Enum.at(parent, idx)),
         true <- to_string(Map.get(node, "type")) == to_string(expected_type),
         true <- nid_ok?(node, props) do
      new_parent =
        case op do
          "delete" -> List.delete_at(parent, idx)
          "move_up" when idx > 0 -> swap_at(parent, idx, idx - 1)
          "move_down" when idx < length(parent) - 1 -> swap_at(parent, idx, idx + 1)
          _ -> parent
        end

      {:ok, put_in_path(ast, parent_path, new_parent)}
    else
      _ -> {:error, :bad_path}
    end
  end

  defp write_node_op(_ast, _op, _path, _type, _props, _opts), do: {:error, :bad_op}

  # A GUESTBOOK IS A KEEPSAKE. Signed on the plans page, it is read on the
  # Memories page the event turns into once it has happened – and a book
  # added by hand on the plans page was missing there, so the notes written
  # to the guest of honour vanished the day the page became a memory
  # (WALK-LOG Journey 37, Found broken 4). The Memories page gets a door onto
  # the same book, in the same op (one undo), unless it already shows it.
  defp keepsake_on_after(ast, %{"type" => "Guestbook", "collection" => c} = node, path)
       when is_binary(c) do
    {prefix, rest} =
      case path do
        ["audiences", tier | r] -> {["audiences", tier], r}
        _ -> {[], path}
      end

    after_path = prefix ++ ["screens", "after"]

    with ["screens", screen | _] when screen != "after" <- rest,
         %{"children" => kids} = page when is_list(kids) <- get_in_path(ast, after_path),
         false <- shows_book?(page, c) do
      copy = Autogenesis.NodeIdentity.stamp_subtree(Map.delete(node, "nid"))
      put_in_path(ast, after_path ++ ["children"], kids ++ [copy])
    else
      _ -> ast
    end
  end

  defp keepsake_on_after(ast, _node, _path), do: ast

  defp shows_book?(%{"type" => "Guestbook", "collection" => c}, c), do: true
  defp shows_book?(%{} = node, c), do: Enum.any?(node, fn {_k, v} -> shows_book?(v, c) end)
  defp shows_book?(list, c) when is_list(list), do: Enum.any?(list, &shows_book?(&1, c))
  defp shows_book?(_, _), do: false

  # Merge validated style props into the node. Unknown keys and illegal
  # values are silently dropped; ""/nil clears the prop.
  defp apply_style(node, props) when is_map(props) do
    type = Map.get(node, "type")

    Enum.reduce(props, node, fn {k, v}, acc ->
      case style_spec(type, k) do
        nil ->
          acc

        # A switch is the one kind where `false` is a value rather than an
        # absence, so its clause has to come BEFORE the shared clear rule.
        {:switch, allowed} ->
          cond do
            v in [nil, ""] -> Map.delete(acc, k)
            v in allowed -> Map.put(acc, k, v)
            true -> acc
          end

        _spec when v in [nil, "", false] -> Map.delete(acc, k)

        # An empty list is the host clearing the questions; a list whose
        # every entry is unusable is a broken write, and refusing it beats
        # wiping what they had.
        :asks ->
          cond do
            v == [] ->
              Map.delete(acc, k)

            is_list(v) ->
              case Autogenesis.Asks.normalize_questions(v) do
                [] -> acc
                questions -> Map.put(acc, k, questions)
              end

            true ->
              acc
          end

        # A host's short words for a platform-written label (days_label).
        # Control characters out, whitespace collapsed, capped – never read
        # as a binding by anything, because the renderer shows it as text.
        {:text, max} ->
          case v do
            s when is_binary(s) ->
              case s |> String.replace(~r/[\x00-\x1f\x7f]/u, " ") |> String.replace(~r/\s+/u, " ") |> String.trim() do
                "" -> Map.delete(acc, k)
                t -> Map.put(acc, k, String.slice(t, 0, max))
              end

            _ ->
              acc
          end

        # The whole list. An empty one is the host taking them all off; a list
        # whose every entry is unusable is a broken write, and refusing it
        # beats wiping what they had (the asks rule).
        :decor ->
          cond do
            v == [] ->
              Map.delete(acc, k)

            is_list(v) ->
              case Autogenesis.Decor.normalize(v) do
                [] -> acc
                items -> Map.put(acc, k, items)
              end

            true ->
              acc
          end

        :decor_add ->
          case Autogenesis.Decor.add(Map.get(acc, "decor", []), v) do
            [] -> Map.delete(acc, "decor")
            items -> Map.put(acc, "decor", items)
          end

        :decor_remove ->
          case Autogenesis.Decor.remove(Map.get(acc, "decor", []), v) do
            [] -> Map.delete(acc, "decor")
            items -> Map.put(acc, "decor", items)
          end

        # Merged over what is there, each part the short text kind; a part
        # left "" goes back to the block's own words.
        :empty_words ->
          case v do
            %{} = words ->
              base = if is_map(acc[k]), do: acc[k], else: %{}

              merged =
                Enum.reduce(~w(title subtitle), base, fn part, m ->
                  case Map.fetch(words, part) do
                    {:ok, w} when is_binary(w) ->
                      case clean_words(w, 120) do
                        "" -> Map.delete(m, part)
                        t -> Map.put(m, part, t)
                      end

                    _ ->
                      m
                  end
                end)

              if merged == %{}, do: Map.delete(acc, k), else: Map.put(acc, k, merged)

            _ ->
              acc
          end

        # Going always stays; Maybe and Can't keep their order.
        :rsvp_options ->
          case v do
            l when is_list(l) ->
              picked = Enum.filter(~w(going maybe no), &(&1 in l))
              if "going" in picked, do: Map.put(acc, k, picked), else: acc

            _ ->
              acc
          end

        # {"by": a row field, "order": asc | desc}.
        :sort_spec ->
          case v do
            %{"by" => by} = spec when is_binary(by) ->
              if Regex.match?(~r/^[A-Za-z_][A-Za-z0-9_]{0,40}$/, by),
                do: Map.put(acc, k, %{"by" => by, "order" => if(spec["order"] == "desc", do: "desc", else: "asc")}),
                else: acc

            _ ->
              acc
          end

        :row_tones ->
          tones = Autogenesis.ComponentReference.shared_prop_enums()["tone"]
          if is_map(v) and map_size(v) <= 128 and
               Enum.all?(v, fn {key, tone} -> is_binary(key) and byte_size(key) <= 128 and tone in tones end),
             do: Map.put(acc, k, v), else: acc

        :field_name ->
          if is_binary(v) and Regex.match?(~r/^[A-Za-z_][A-Za-z0-9_]{0,40}$/, v), do: Map.put(acc, k, v), else: acc

        :hex -> if valid_hex?(v), do: Map.put(acc, k, normalize_hex(v)), else: acc
        :bool -> if v == true, do: Map.put(acc, k, true), else: acc

        # A FONT FAMILY, or one of the ten theme pairing tokens. Admitted by
        # shape rather than by membership, because the whole point is that the
        # set is open — and refused by the SAME test the generated path uses
        # (`ThemeTokenValidator`), so a face a host may pick and a face a model
        # may write cannot come apart. Case and spacing are preserved: the font
        # loader is case-sensitive, and "dancing script" fetches nothing.
        :family ->
          case Autogenesis.ThemeTokenValidator.family_value(v) do
            nil -> acc
            f -> Map.put(acc, k, f)
          end

        {:int, min, max} ->
          case clamp_int(v, min, max) do
            n when is_integer(n) -> Map.put(acc, k, n)
            _ -> acc
          end

        # A fraction (scrim). Refused outside the range, like the ints, and
        # kept to two places so a slider cannot store 0.550000001.
        {:num, min, max} ->
          case to_num(v) do
            n when is_number(n) and n >= min and n <= max -> Map.put(acc, k, Float.round(n * 1.0, 2))
            _ -> acc
          end
        allowed when is_list(allowed) -> if v in allowed, do: Map.put(acc, k, v), else: acc
      end
    end)
  end

  # A second, exact race guard on top of the type fingerprint: when the client
  # knows the node's platform-stamped nid, it sends it with the op and the
  # server refuses a mismatch (the tree changed under the client).
  defp nid_ok?(node, props) do
    expected = if is_map(props), do: props["nid"], else: nil
    actual = Map.get(node, "nid")

    case {expected, actual} do
      {e, a} when is_binary(e) and e != "" and is_binary(a) and a != "" -> e == a
      _ -> true
    end
  end

  defp apply_style(node, _props), do: node

  # Int-valued style props (level, columns, span, …): accept int or numeric
  # string, refuse anything outside the prop's closed range (never clamp
  # silently — an out-of-range tap is a client bug worth not masking).
  defp clamp_int(v, min, max) when is_integer(v) and v >= min and v <= max, do: v

  defp clamp_int(v, min, max) when is_binary(v) do
    case Integer.parse(v) do
      {n, ""} when n >= min and n <= max -> n
      _ -> nil
    end
  end

  defp clamp_int(_, _, _), do: nil

  defp to_num(v) when is_number(v), do: v

  defp to_num(v) when is_binary(v) do
    case Float.parse(v) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp to_num(_), do: nil

  defp clean_words(s, max),
    do: s |> String.replace(~r/[\x00-\x1f\x7f]/u, " ") |> String.replace(~r/\s+/u, " ") |> String.trim() |> String.slice(0, max)

  defp valid_hex?(v),
    do: is_binary(v) and Regex.match?(~r/^#[0-9A-Fa-f]{6}$/, String.trim(v))

  defp normalize_hex(v), do: v |> String.trim() |> String.upcase()

  @doc """
  Strip every owner per-node color override (accent/accent2) from the UI —
  the one-tap "back to the theme" reset. Only UI nodes (maps with a "type")
  are touched, so the app-level theme's own accents are untouched.
  """
  def clear_node_styles(ast) when is_map(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Map.put(ast, "screens", strip_styles(screens))

      _ ->
        case Map.get(ast, "ui") do
          ui when is_map(ui) -> Map.put(ast, "ui", strip_styles(ui))
          _ -> ast
        end
    end
  end

  def clear_node_styles(ast), do: ast

  defp strip_styles(v) when is_map(v) do
    v = if is_map_key(v, "type"), do: Map.drop(v, ["accent", "accent2"]), else: v
    Map.new(v, fn {k, val} -> {k, strip_styles(val)} end)
  end

  defp strip_styles(v) when is_list(v), do: Enum.map(v, &strip_styles/1)
  defp strip_styles(v), do: v

  # Both base and forked surfaces use the renderer’s real child locations.
  # Inserts need an existing receiving list or an explicitly supported empty slot.
  defp validate_path_grammar(ast, path) when is_list(path) and length(path) <= @max_path_len do
    case Enum.split(path, -1) do
      {parent, [i]} when is_integer(i) and i >= 0 ->
        if Autogenesis.Builds.NodeLocation.list?(ast, parent), do: :ok, else: :error

      _ ->
        case Autogenesis.Builds.NodeLocation.at(ast, path) do
          {kind, _} when kind in [:branch, :single] -> :ok
          _ -> :error
        end
    end
  end

  defp validate_path_grammar(_, _), do: :error

  # The children list an insert addresses. A container whose "children" key
  # doesn't exist yet is a legal empty slot — but ONLY when the container node
  # itself exists (otherwise put_in_path would fabricate tree structure from a
  # crafted path).
  defp insert_parent(ast, parent_path) do
    case {Enum.split(parent_path, -2), get_in_path(ast, parent_path)} do
      {{part_path, ["slots", _name]}, current} ->
        case {get_in_path(ast, part_path), current} do
          {%{"type" => _}, list} when is_list(list) -> {:ok, list}
          {%{"type" => _}, nil} -> {:ok, []}
          _ -> :error
        end

      {_, _} ->
        insert_parent_list(ast, parent_path)
    end
  end

  defp insert_parent_list(ast, parent_path) do
    case get_in_path(ast, parent_path) do
      list when is_list(list) ->
        {:ok, list}

      nil ->
        if Autogenesis.Builds.NodeLocation.list?(ast, parent_path), do: {:ok, []}, else: :error

      _ ->
        :error
    end
  end

  # Is this destination slot inside the moving node's own subtree? Strictly
  # LONGER than the source path, not merely prefixed by it: an equal path is
  # the node's current slot, i.e. a drag released where it started, which is
  # a no-op and not an error. Refusing that would turn every abandoned drag
  # into a red error toast.
  defp descendant_slot?(to, path), do: length(to) > length(path) and List.starts_with?(to, path)

  # May this children array receive a dragged block? A list that already
  # holds children answers yes on its own evidence — the renderer is painting
  # children there right now. An EMPTY (or absent) children array has no such
  # evidence, so the container's own type has to be on the whitelist;
  # otherwise a crafted path could grow a children array on a Text node and
  # hide a subtree the renderer will never paint.
  defp host_ok?(_ast, _parent_path, [_ | _]), do: true

  defp host_ok?(ast, parent_path, _empty) do
    case {List.last(parent_path), get_in_path(ast, Enum.drop(parent_path, -1))} do
      {"children", %{"type" => type}} -> type in @host_types
      _ -> Autogenesis.Builds.NodeLocation.list?(ast, parent_path)
    end
  end

  # Re-address a destination slot against the tree AFTER the source node has
  # been removed. Only paths that run through the source's own parent are
  # affected, and only at the one segment that indexes that parent's
  # children: every sibling after the hole shifts down by one.
  #
  # This is what makes a same-parent drag land where it was dropped. Dragging
  # index 1 to index 4 in a six-child section: the removal turns the old
  # index 4 into index 3, and inserting at 3 puts the block between what the
  # owner saw as 3 and 4. Without the shift it lands one slot late — the
  # classic off-by-one every reorder implementation meets exactly once.
  defp shift_for_removal(to, src_parent_path, src_idx) do
    if List.starts_with?(to, src_parent_path) do
      depth = length(src_parent_path)

      List.update_at(to, depth, fn
        i when is_integer(i) and i > src_idx -> i - 1
        i -> i
      end)
    else
      to
    end
  end

  # Insert race guard: when the client pins the sibling above the slot, the
  # node at idx-1 must still carry that nid. Lenient like nid_ok? — enforced
  # only when the client actually sent one (end-of-section appends don't).
  defp after_nid_ok?(parent, idx, props) do
    case is_map(props) && props["after_nid"] do
      e when is_binary(e) and e != "" ->
        prev = if idx > 0, do: Enum.at(parent, idx - 1)
        is_map(prev) and Map.get(prev, "nid") == e

      _ ->
        true
    end
  end

  # Content seeds land in the SAME surface doc the insert addressed: a fork
  # carries its own "state" seeds (Builds.load_state mounts the viewer's
  # surface), so seeding only the base tree would leave a fork's new text
  # unresolved for viewers who never mount the base.
  # CRUD-PLAN §4E — a fragment's actions, on_mount names and pointers join
  # the tree the node lands in (the external fork for a fork path). Names were
  # allocated fresh by the recipe; a collision anyway, or a pointer the page
  # already declares, refuses the whole insert rather than overwriting. (A
  # vote is the exception: `poll` is a list, and a new vote joins it.)
  @doc "Apply a saved section's declared event pointers using the palette’s collision rules."
  def merge_saved_pointers(ast, entries) do
    Enum.reduce_while(entries, {:ok, ast}, fn {name, spec}, {:ok, tree} ->
      if pointer_fits?(tree, name, spec),
        do: {:cont, {:ok, merge_pointers(tree, %{name => spec})}},
        else: {:halt, {:error, "The destination already has a conflicting #{name}."}}
    end)
  end

  defp merge_fragment_extras(ast, extras, _path) when extras == %{}, do: {:ok, ast}

  defp merge_fragment_extras(ast, extras, ["audiences", "external" | _]) do
    fork = get_in(ast, ["audiences", "external"])

    if is_map(fork) do
      with {:ok, merged} <- merge_fragment_extras(fork, extras, []),
           do: {:ok, put_in(ast, ["audiences", "external"], merged)}
    else
      {:error, :bad_path}
    end
  end

  defp merge_fragment_extras(tree, extras, _path) do
    actions = Map.get(tree, "actions") || %{}
    new_actions = Map.get(extras, "actions") || %{}
    pointers = Map.get(extras, "pointers") || %{}

    # GROUP-PICKS: a vote brings more than actions — the place vote needs its
    # collections' schemas, the tally's derived keys and the suggestion field's
    # local draft. Same rule as actions: fresh names, and a clash refuses the
    # whole insert rather than overwriting anything the page already has.
    maps = ~w(schemas derived_keys local)

    clash? =
      Enum.any?(maps, fn k ->
        have = Map.get(tree, k) || %{}
        Enum.any?(Map.keys(Map.get(extras, k) || %{}), &Map.has_key?(have, &1))
      end)

    cond do
      clash? ->
        {:error, :bad_path}

      Enum.any?(Map.keys(new_actions), &Map.has_key?(actions, &1)) ->
        {:error, :bad_path}

      Enum.any?(pointers, fn {k, v} -> not pointer_fits?(tree, k, v) end) ->
        {:error, :bad_path}

      true ->
        tree =
          Enum.reduce(maps, tree, fn k, t ->
            case Map.get(extras, k) do
              %{} = add when map_size(add) > 0 ->
                Map.put(t, k, Map.merge(Map.get(t, k) || %{}, add))

              _ ->
                t
            end
          end)

        on_mount =
          case Map.get(tree, "on_mount") do
            l when is_list(l) -> l
            _ -> []
          end

        tree =
          tree
          |> then(fn t -> if new_actions == %{}, do: t, else: Map.put(t, "actions", Map.merge(actions, new_actions)) end)
          |> then(fn t ->
            case Map.get(extras, "on_mount") do
              [_ | _] = names -> Map.put(t, "on_mount", on_mount ++ names)
              _ -> t
            end
          end)
          |> merge_pointers(pointers)

        {:ok, tree}
    end
  end

  # COMPONENT-CONTRACT-PLAN §3b: an event may carry SEVERAL votes, so a
  # recipe's `poll` entry joins the page's list rather than claiming the key.
  # It is still refused when it would clash: a second vote over the same
  # options list (the list is what names a vote), or a second vote that
  # settles the place (the event has one). Every other pointer is one per
  # page, and one the page already declares refuses the insert.
  defp pointer_fits?(tree, "poll", %{} = entry) do
    have = List.wrap(Map.get(tree, "poll"))

    not Enum.any?(have, &(is_map(&1) and &1["source"] == entry["source"])) and
      not (entry["settles"] == "place" and Enum.any?(have, &match?(%{"settles" => "place"}, &1)))
  end

  # DAYS-AND-SLOTS-PLAN §B7: several lists too – a second bring list joins
  # the page's claims, refused only over a list the page already declares.
  defp pointer_fits?(tree, "claims", %{} = entry) do
    have =
      case Map.get(tree, "claims") do
        %{} = one -> [one]
        l when is_list(l) -> l
        _ -> []
      end

    not Enum.any?(have, &(is_map(&1) and &1["source"] == entry["source"]))
  end

  defp pointer_fits?(tree, name, _spec), do: not Map.has_key?(tree, name)

  # ONE PLACE VOTE PER EVENT (Sep 25 2026): a block bringing a PlaceVote is
  # refused on a page that already has one – or an older pointer vote that
  # settles the place – as the pointer above refuses a second settling vote.
  # The palette tile already hides; this is the guard behind it.
  # (`Autogenesis.PlaceVoteValidator` holds the same rule for the builder.)
  defp second_place_vote?(ast, node) do
    Autogenesis.PlaceVote.present?(node) and
      (Autogenesis.PlaceVote.present?(ast) or Autogenesis.Poll.place_spec(ast) != nil)
  end

  defp merge_pointers(tree, pointers) do
    Enum.reduce(pointers, tree, fn
      {"poll", %{} = entry}, t -> Map.put(t, "poll", List.wrap(Map.get(t, "poll")) ++ [entry])
      # One list stays the map it always was; a second makes it a list.
      {"claims", %{} = entry}, t ->
        case Map.get(t, "claims") do
          %{} = one -> Map.put(t, "claims", [one, entry])
          l when is_list(l) -> Map.put(t, "claims", l ++ [entry])
          _ -> Map.put(t, "claims", entry)
        end

      {name, spec}, t -> Map.put(t, name, spec)
    end)
  end

  defp merge_state_seeds(ast, seeds, _path) when not (is_map(seeds) and map_size(seeds) > 0),
    do: ast

  defp merge_state_seeds(ast, seeds, ["audiences", tier | _]) when tier == "external" do
    update_in_path(ast, ["audiences", tier], fn
      surface when is_map(surface) ->
        Map.update(surface, "state", seeds, fn
          state when is_map(state) -> Map.merge(seeds, state)
          _ -> seeds
        end)

      other ->
        other
    end)
  end

  defp merge_state_seeds(ast, seeds, _path) do
    Map.update(ast, "state", seeds, fn
      state when is_map(state) -> Map.merge(seeds, state)
      _ -> seeds
    end)
  end

  defp update_in_path(data, [], fun), do: fun.(data)

  defp update_in_path(data, [k | rest], fun) when is_map(data) and is_binary(k),
    do: Map.put(data, k, update_in_path(Map.get(data, k), rest, fun))

  defp update_in_path(data, _path, _fun), do: data

  defp get_in_path(data, []), do: data

  defp get_in_path(data, [k | rest]) when is_map(data) and is_binary(k),
    do: get_in_path(Map.get(data, k), rest)

  defp get_in_path(data, [i | rest]) when is_list(data) and is_integer(i),
    do: get_in_path(Enum.at(data, i), rest)

  defp get_in_path(_, _), do: nil

  defp put_in_path(_data, [], value), do: value

  defp put_in_path(data, [k | rest], value) when is_map(data) and is_binary(k),
    do: Map.put(data, k, put_in_path(Map.get(data, k), rest, value))

  defp put_in_path(data, [i | rest], value) when is_list(data) and is_integer(i),
    do: List.replace_at(data, i, put_in_path(Enum.at(data, i), rest, value))

  # A block's second copy: no nids (the caller stamps fresh ones), and every
  # `$state._c<N>` word slot it binds re-pointed at a fresh key, seeded with
  # the words it shows now. Keys are allocated above the highest `_c<N>` in
  # the whole document (forks included), as an insert allocates them.
  defp copy_block(node, ast, surface, overrides) do
    json = node |> strip_nids() |> Jason.encode!()

    used =
      Regex.scan(~r/\$state\.(_c\d+)/, json)
      |> Enum.map(&List.last/1)
      |> Enum.uniq()

    top =
      Regex.scan(~r/_c(\d{1,6})/, Jason.encode!(ast))
      |> Enum.map(fn [_, n] -> String.to_integer(n) end)
      |> Enum.max(fn -> 0 end)

    {pairs, _} = Enum.map_reduce(used, top, fn old, n -> {{old, "_c#{n + 1}"}, n + 1} end)
    state = Map.get(surface, "state") || %{}
    seeds = Map.new(pairs, fn {old, new} -> {new, Map.get(overrides, old, Map.get(state, old))} end)

    copied =
      Enum.reduce(pairs, json, fn {old, new}, acc ->
        String.replace(acc, ~r/\$state\.#{old}(?!\d)/, "$state." <> new)
      end)

    {Jason.decode!(copied), seeds}
  end

  defp strip_nids(%{} = node), do: node |> Map.delete("nid") |> Map.new(fn {k, v} -> {k, strip_nids(v)} end)
  defp strip_nids(list) when is_list(list), do: Enum.map(list, &strip_nids/1)
  defp strip_nids(v), do: v

  # The Memories page, started empty when an insert addresses it and the
  # tree has screens but no "after" yet (under an audience fork too).
  defp ensure_after_screen(ast, path) do
    {prefix, rest} =
      case path do
        ["audiences", tier | rest] -> {["audiences", tier], rest}
        _ -> {[], path}
      end

    with ["screens", "after", "children" | _] <- rest,
         %{} = surface <- if(prefix == [], do: ast, else: get_in_path(ast, prefix)),
         %{} = screens when map_size(screens) > 0 <- Map.get(surface, "screens"),
         false <- Map.has_key?(screens, "after") do
      surface = put_in(surface, ["screens", "after"], %{"type" => "Page", "children" => []})
      if prefix == [], do: surface, else: put_in_path(ast, prefix, surface)
    else
      _ -> ast
    end
  end

  # COMPONENT-CONTRACT-PLAN §4: an insert straight into a platform part's
  # slot names one the part declares and brings a display block. Deeper
  # inserts (into a Flex inside a slot) are held to the same rule by the
  # validator gate, where `PartSlotValidator` runs.
  defp slot_ok?(ast, parent_path, node) do
    case Enum.split(parent_path, -2) do
      {part_path, ["slots", name]} ->
        case get_in_path(ast, part_path) do
          %{"type" => type} ->
            name in Autogenesis.ComponentReference.slots_for(type) and
              Map.get(node, "type") in Autogenesis.ComponentReference.slot_blocks()

          _ ->
            false
        end

      _ ->
        true
    end
  end

  # The first block in a part's slots makes the "slots" map it lives in.
  defp ensure_slot_map(ast, parent_path) do
    case Enum.split(parent_path, -2) do
      {part_path, ["slots", _name]} ->
        case get_in_path(ast, part_path ++ ["slots"]) do
          m when is_map(m) -> ast
          _ -> put_in_path(ast, part_path ++ ["slots"], %{})
        end

      _ ->
        ast
    end
  end

  defp swap_at(list, i, j) do
    a = Enum.at(list, i)
    b = Enum.at(list, j)
    list |> List.replace_at(i, b) |> List.replace_at(j, a)
  end
end
