defmodule Autogenesis.AstRepair do
  @moduledoc """
  The single mechanical-repair pipeline, run BEFORE validation in BOTH the
  fresh-build and edit paths (so the two can't drift, and edits stop paying a
  fix_code round-trip for issues the build path would have fixed).

  Every step is UNAMBIGUOUS and IDEMPOTENT — it only applies a fix that has
  exactly one correct answer:

    * rename a known component/topic synonym to its canonical type
    * stub a missing TabPanel               (TabIntegrityValidator.repair)
    * add a missing-but-inferable state key  (StateBindingValidator.repair)
    * inject an "all" filter option / regen mismatched options from baked data
                                             (FilterIntegrityValidator.repair)
    * default a missing initial_screen       (AstIntegrityValidator.repair)
    * clamp/dedup/truncate scheduled_actions (ScheduleValidator.repair)
    * unwrap a `then` the conditional clause silently ignores, and turn a
      self-append concat into append_string   (ActionShapeRepair)
    * chain a list-producing derived key read as one record into array_first
                                             (DerivedShapeRepair)
    * add the missing on_mount collection_query for a rendered collection
                                             (CollectionHydrationRepair)
    * declare every referenced $local key in the "local" map
                                             (LocalDefaultRepair)
    * add the Memories page a tree came back without
                                             (MemoriesPageRepair)

  Anything that needs intent (inventing a missing action's logic, rewriting an
  invalid expression) is deliberately NOT repaired here — it still falls through
  to fix_code. Order matters: synonym renames run first so the structural
  repairs see canonical component/topic names.
  """

  require Logger

  def repair_all(ast) when is_map(ast) do
    Enum.reduce(steps(), ast, fn {name, fun}, acc -> safe(acc, name, fun) end)
  end

  def repair_all(ast), do: ast

  # Em dash (U+2014) -> en dash (U+2013) across every string VALUE in the AST,
  # recursively. Map keys are left untouched (they are component/prop
  # identifiers, never prose). Non-string leaves pass through unchanged.
  # Idempotent: an en dash is not rewritten, so re-running is a no-op.
  @em_dash "\u{2014}"
  @en_dash "\u{2013}"

  def normalize_typography(ast), do: deep_endash(ast)

  defp deep_endash(s) when is_binary(s), do: String.replace(s, @em_dash, @en_dash)

  defp deep_endash(m) when is_map(m),
    do: Map.new(m, fn {k, v} -> {k, deep_endash(v)} end)

  defp deep_endash(l) when is_list(l), do: Enum.map(l, &deep_endash/1)

  defp deep_endash(v), do: v

  # The pipeline as NAMED steps, so a crashing step is identified in the log
  # (an anonymous "step raised, skipping" hid a broken step for weeks — its
  # repairs silently stopped running and the class it fixed re-appeared as
  # fix_code retries). Order matters and is unchanged: synonym renames first,
  # NodeIdentity.stamp last.
  defp steps do
    [
      {"alias_components", &Autogenesis.AstRepair.Synonyms.alias_components/1},
      # A bound AudioPlayer is a "song of the moment" slot, which MediaCard now
      # owns. Runs in the rename phase, beside the other type migrations, so
      # every later pass sees the canonical component.
      {"migrate_bound_audio_to_media_card", &Autogenesis.AstRepair.Synonyms.migrate_bound_audio_to_media_card/1},
      # Pick controls (Select/RadioGroup/MultiSelect/SegmentedControl/SpinWheel
      # and select-type form-composite fields) emitted with "choices"/"items"
      # instead of "options": one unambiguous rename. Runs right after
      # component aliasing so it sees canonical types.
      {"alias_option_keys", &Autogenesis.AstRepair.Forms.alias_option_keys/1},
      {"alias_topics", &Autogenesis.AstRepair.Synonyms.alias_topics/1},
      # EARLY, before any step that READS a derived key's source: a derived
      # `source` is a bare state key, not a binding, and "$state.x" there makes
      # both engines resolve empty — silently zeroing every count/sum/filter in
      # the app. See normalize_derived_sources/1.
      {"normalize_derived_sources", &Autogenesis.AstRepair.Bindings.normalize_derived_sources/1},
      # A list's seed written as its one row – read as empty by both engines
      # (WALK-LOG journey 7). Early, before anything counts or derives from it.
      {"wrap_single_row_seeds", &Autogenesis.AstRepair.Bindings.wrap_single_row_seeds/1},
      # A board grouping a `data_source` (which never groups) reads `source`
      # (the review of Journeys 35–36: blank Memories boards).
      {"group_on_source", &Autogenesis.AstRepair.Bindings.group_on_source/1},
      # FIRST: expand the model's one-token "vibe" into a concrete theme, so
      # every downstream repair/validator sees the same theme shape.
      {"vibes_expand", &Autogenesis.Vibes.expand_ast/1},
      {"prune_empty_nodes", &Autogenesis.AstRepair.Contracts.prune_empty_nodes/1},
      # A typeless wrapper that still HOLDS children is unambiguously a
      # Container — render its subtree instead of bouncing the whole AST to
      # fix_code over a missing "type".
      {"fix_typeless_wrappers", &Autogenesis.AstRepair.Contracts.fix_typeless_wrappers/1},
      # A Match case keyed "null"/"nil"/"none" never fires: a null value
      # resolves to "" — alias the empty-string case alongside it.
      {"alias_match_null_cases", &Autogenesis.AstRepair.Contracts.alias_match_null_cases/1},
      {"hoist_inline_on_mount", &Autogenesis.AstRepair.Contracts.hoist_inline_on_mount/1},
      {"normalize_component_contracts", &Autogenesis.AstRepair.Contracts.normalize_component_contracts/1},
      # Fold the silently-ignored role-VIEW gate spellings on a UI node
      # (owner_only:true, bare string "roles":[...]) onto the one the renderer
      # honors, "visible_roles". Runs before ast_integrity_repair so its
      # visible_roles -> host_only propagation secures the actions behind
      # the now-effective gate.
      {"normalize_listrow_trailing", &Autogenesis.AstRepair.Contracts.normalize_listrow_trailing/1},
      {"normalize_gating_vocab", &Autogenesis.AstRepair.Navigation.normalize_gating_vocab/1},
      # Enum props: snap case/near-miss values to the renderer's closed sets,
      # drop the unrecognizable (the default was already what rendered — this
      # just makes it explicit). Runs after alias/contract normalization so it
      # sees canonical component types. Saves a fix_code roundtrip per miss.
      {"prop_enum_repair", &Autogenesis.PropEnumRepair.repair/1},
      {"fix_derived_prefix_bindings", &Autogenesis.AstRepair.Expressions.fix_derived_prefix_bindings/1},
      {"fix_bare_binding_roots", &Autogenesis.AstRepair.Navigation.fix_bare_binding_roots/1},
      {"normalize_durable_binds", &Autogenesis.AstRepair.Navigation.normalize_durable_binds/1},
      # A form composite's field draft bound to "$state.X" makes typing a
      # server round-trip per keystroke (refused outright for external
      # viewers — the field reads as dead). When $state.X is referenced
      # NOWHERE else in the document, moving the draft to $local.X is the one
      # correct fix; any other reference means intent, so it falls through to
      # RequiredPropsValidator -> fix_code instead.
      {"normalize_form_draft_binds", &Autogenesis.AstRepair.Forms.normalize_form_draft_binds/1},
      {"synthesize_navigate_actions", &Autogenesis.AstRepair.Navigation.synthesize_navigate_actions/1},
      # "scroll_to_<anchor>" referenced but never defined is navigation's
      # sibling slip — the intent is IN the id, so synthesize the action.
      {"synthesize_scroll_actions", &Autogenesis.AstRepair.Contracts.synthesize_scroll_actions/1},
      # An EditInline with a durable "bind" but no wired save action is the
      # platform's job to complete — the model kept hand-writing a one-line
      # owner-only update_state per editable field and, when it forgot, left a
      # dead "tap to edit" affordance. Synthesize the gated write from the bind.
      # BEFORE propagate_owner_only_visibility so the owner_only gate propagates.
      {"synthesize_editinline_saves", &Autogenesis.AstRepair.Navigation.synthesize_editinline_saves/1},
      # THE HOST'S PLAN IS NEVER PER-ROUND (walk, Journey 16): an epochs
      # block naming the host's words, a schedule or a claim list is cut back
      # to what guests add. After the EditInline saves, so their binds count.
      {"epochs_keep_host_written", &Autogenesis.Epochs.strip_host_written/1},
      # The next-one block goes after the opening banner, never above it.
      {"next_up_after_opening", &Autogenesis.AstRepair.Navigation.next_up_after_opening/1},
      # A swipe-only row action is undiscoverable and unreachable without a
      # pointer. InteractionValidator rejects it and had no repair, so it cost
      # three fix_code passes on the commonest archetype there is (to-do,
      # packing, shopping). One correct fix — a visible control wired to the
      # same action — so mechanize it.
      {"synthesize_swipe_twin", &Autogenesis.AstRepair.Synonyms.synthesize_swipe_twin/1},
      # `manage: true` on a collection-backed List/Table — the read-side sibling
      # of CollectionForm's self-wiring save. Synthesizes the edit/delete
      # actions, the row affordances and the form, so a managed list costs one
      # node instead of six interdependent ones. MUST precede
      # collection_form_repair (which wires the synthesized form's save) and
      # collection_hydration_repair (which loads the data_source it defaults).
      {"managed_list_repair", &Autogenesis.ManagedListRepair.repair/1},
      # HOST-PLAN §1c: a hand-rolled RSVP (caller-keyed upsert into a
      # rsvps/attendance list with a going-ish field) becomes the platform
      # Rsvp component, so old builds and stale exemplars inherit the
      # primitive on their next evolve. Before collection_form_repair /
      # hydration so nothing wires saves or loads for the removed list.
      {"rsvp_repair", &Autogenesis.RsvpRepair.repair/1},
      # CARE-PLAN §1g: a hand-rolled dietary/allergy pick control feeding a row
      # field is what the Rsvp step now collects — narrow, see the module.
      {"needs_repair", &Autogenesis.NeedsRepair.repair/1},
      # A fork referencing an action its OWN actions map lacks, while a
      # sibling surface defines it, has exactly one correct fix: clone it.
      # Same family as the synthesize_* steps above: close the CRUD loop a
      # CollectionForm already implied with its `collection` prop, when its
      # submit/delete action is missing or dangles. Strictly additive — an
      # authored action always wins.
      {"collection_form_repair", &Autogenesis.CollectionFormRepair.repair/1},
      # AFTER collection_form_repair (submit actions it synthesizes are visible)
      # and after normalize_form_draft_binds (field binds have reached their
      # final $local form): a create-submit clears every draft its own form
      # declares, so the next entry starts empty.
      {"form_clear_bind_repair", &Autogenesis.AstRepair.Forms.form_clear_bind_repair/1},
      # Right after it: that pass puts the clear on the FIRST create step, so
      # a later step reading the same draft read it empty ("Bo is bringing 0",
      # WALK-LOG journey 4). Clears a later step still reads move to the end.
      {"defer_clears_read_later", &Autogenesis.AstRepair.Forms.defer_clears_read_later/1},
      {"adopt_sibling_actions", &Autogenesis.AstRepair.Contracts.adopt_sibling_actions/1},
      {"fix_screen_nav_target", &Autogenesis.AstRepair.Navigation.fix_screen_nav_target/1},
      # SCREEN ROLES: a focused task (add/edit/log/detail) modelled as its own
      # full nav screen should be an OVERLAY over its parent, not a full swap
      # that tears down the list and clutters the nav. Mark such screens
      # present:"sheet" and drop their nav item — but ONLY when an inbound
      # navigate edge already exists (so reachability is preserved) and the
      # screen isn't the initial/role-home or a settings/manage config home
      # (those STAY nav destinations). Runs AFTER synthesize_navigate_actions
      # (navigate_to shorthand is now real navigate edges) and BEFORE
      # fix_nav_integrity (which tidies a nav that drops below 2 items).
      {"rearchitect_focused_screens", &Autogenesis.AstRepair.Navigation.rearchitect_focused_screens/1},
      # The collections MACRO generates screens but never nav, so a model that
      # declares "collections" and then writes its own nav orphans the whole
      # feature. BEFORE fix_nav_integrity (which tidies the nav this may add)
      # and before ast_integrity_repair (whose reachability check is what
      # otherwise reports it, at two fix_code passes).
      {"wire_macro_screens", &Autogenesis.AstRepair.Contracts.wire_macro_screens/1},
      {"fix_nav_integrity", &Autogenesis.AstRepair.Navigation.fix_nav_integrity/1},
      # NAV-PLAN §3: a nav bar the GUESTS cannot use is chrome with nothing in
      # it. AFTER fix_nav_integrity (items resolved, dead ones dropped) and
      # after rearchitect_focused_screens (sheet items already gone), so what
      # is left is what the shell would really draw.
      {"collapse_host_only_nav", &Autogenesis.AstRepair.Navigation.collapse_host_only_nav/1},
      {"fix_wikimedia_svg_images", &Autogenesis.AstRepair.Expressions.fix_wikimedia_svg_images/1},
      {"normalize_update_state_values", &Autogenesis.AstRepair.Navigation.normalize_update_state_values/1},
      {"normalize_action_shapes", &Autogenesis.AstRepair.Contracts.normalize_action_shapes/1},
      # A bound input with an "action_id" whose action does nothing but mutate
      # the SAME root the bind writes is a DOUBLE-WRITE: the renderer fires
      # action_id after the bind update (_emitInput), so the action flips the
      # value straight back — the toggle springs to where it started (shipped:
      # build 115's reminder toggle). The bind is the intended write; drop the
      # redundant action_id, and the action itself when nothing else fires it.
      # Unambiguous: only fires when EVERY leaf of the action mutates the bind
      # root and nothing else. An action that ALSO toasts/navigates is real
      # post-write behavior and is left alone.
      {"drop_redundant_bind_actions", &Autogenesis.AstRepair.Bindings.drop_redundant_bind_actions/1},
      # "owner_only"/"host_only"/"open_to" on a NESTED step authorizes nothing.
      # authorize_action (build_channel) reads only the NAMED action's top
      # level, and "owner_only" appears nowhere in action_executor at all — so
      # a step carrying one is a fully open action that READS as gated. A
      # sequence runs or it doesn't, so hoisting is the only correct reading.
      # BEFORE ast_integrity_repair, whose privileged-gate propagation inspects
      # the action's top-level guard.
      {"hoist_action_authorization", &Autogenesis.AstRepair.Contracts.hoist_action_authorization/1},
      # The write_action channel always delivers {"value": ...}; an action that
      # reads the whole payload stores the wrapper instead of the number.
      {"write_action_payload_repair", &Autogenesis.AstRepair.Bindings.write_action_payload_repair/1},
      # A Button/Link wired to an open_url action that carries NO url, where the
      # button ALSO passes no action_payload, is a dead "open link" button (the
      # executor and the Dart short-circuit both resolve an empty URL → nothing
      # happens). When the button gates itself on a single $…url path
      # (visible_when/show — "only show this when the row has a link"), that
      # path IS the link to open: inject it as the button's action_payload.
      # Unambiguous and idempotent; anything without that gate signal is left
      # for fix_code.
      {"wire_dead_open_url_buttons", &Autogenesis.AstRepair.Bindings.wire_dead_open_url_buttons/1},
      # AFTER normalize_update_state_values (so "value" is already "value_source"):
      # unwrap a `then` the conditional clause would silently ignore, and turn a
      # self-append concat in update_state.value_source into a real
      # append_string. Both are shapes the executor drops on the floor today.
      {"action_shape_repair", &Autogenesis.ActionShapeRepair.repair/1},
      # Scheduled llm_prompt hygiene: the schedule owns regeneration (a fresh
      # entry fires on the next sweep), and the auto _pending flag owns the
      # loading UI — so drop literal placeholder overwrites and on_mount
      # re-runs that blank the saved result on every open.
      {"modernize_llm_schedules", &Autogenesis.AstRepair.Forms.modernize_llm_schedules/1},
      {"strip_owner_only_reads", &Autogenesis.AstRepair.Forms.strip_owner_only_reads/1},
      {"fix_editinline_payload_reads", &Autogenesis.AstRepair.Navigation.fix_editinline_payload_reads/1},
      # The hand-pasted payment-link pattern the OLD catalog taught (pay_link in
      # state + a paste-your-link EditInline + an owner_only save + a Button
      # gated on it) is exactly what ProfilePrimitiveValidator rejects, and that
      # validator has no repair — so it was a straight path to the fallback card
      # for every "take payment" prompt. Exactly one correct fix exists
      # (PayButton, which reads the owner's profile handle), so mechanize it.
      # MUST precede state_binding_repair: it removes the state key, and the
      # binding repair would re-declare it from any surviving reference.
      {"pay_link_repair", &Autogenesis.PayLinkRepair.repair/1},
      # BEFORE expression_repair: the JS ternary ("A ? B : C") is not in ANY of
      # this platform's grammars, and every place it lands has exactly one
      # correct rewrite. See ternary_repair/1.
      {"ternary_repair", &Autogenesis.AstRepair.Expressions.ternary_repair/1},
      # A derived_keys SPEC used as a payload value writes the spec map itself
      # into the record. The accumulator form has one correct rewrite.
      # See payload_derivation_repair/1.
      {"payload_derivation_repair", &Autogenesis.AstRepair.Contracts.payload_derivation_repair/1},
      {"expression_repair", &Autogenesis.ExpressionRepair.repair/1},
      # "A && B" in a conditional's condition is a guaranteed build failure that
      # nests away mechanically. See split_boolean_conditions/1.
      {"split_boolean_conditions", &Autogenesis.AstRepair.Expressions.split_boolean_conditions/1},
      # An operator inside a visibility gate ("show": "$state.x == 5") is the
      # ALWAYS-TRUE silent failure: the $path interpolates and the operator
      # stays literal, so the gate never gates. App-level cases have exactly one
      # correct fix — hoist the condition into a synthesized all_of/any_of
      # derived key and gate on that key. Row-scoped cases ($item/iterator
      # paths) can't be a derived key and fall through to UiExpressionValidator.
      {"gate_expression_repair", &Autogenesis.AstRepair.Synonyms.gate_expression_repair/1},
      # Money baked as a display string ("price": "$3.50") silently breaks
      # array_sum/avg and locale currency. One correct fix: coerce the literal
      # to a number and pipe the field's bare inline reads through | currency.
      {"money_literal_repair", &Autogenesis.AstRepair.Synonyms.money_literal_repair/1},
      {"tab_integrity_repair", &Autogenesis.TabIntegrityValidator.repair/1},
      {"state_binding_repair", &Autogenesis.StateBindingValidator.repair/1},
      # AFTER state_binding_repair on purpose: drops state seeds and derived
      # keys that collide with the runtime-owned "<ai target>_pending"/
      # "_error" flags — including any a prior seeding pass introduced.
      # Deleting a declaration the runtime owns has exactly one correct
      # answer; UI bound to the key keeps working (the runtime writes it).
      # A shadowing derived key silently killed the failure Alert in
      # build 133 ("2048"). Action WRITES to those flags are intent, not
      # mechanics — left to ReservedKeyValidator + fix_code.
      {"reserved_key_repair", &Autogenesis.ReservedKeyValidator.repair/1},
      {"filter_integrity_repair", &Autogenesis.FilterIntegrityValidator.repair/1},
      # BEFORE ast_integrity_repair (and so before validation): resolve modal
      # wiring that is mechanically decidable. Runs late enough that screen
      # shape is final (rearchitect_focused_screens / fix_nav_integrity have
      # both run), so "which screen is this Modal on?" has a stable answer.
      {"modal_integrity_repair", &Autogenesis.AstRepair.Bindings.modal_integrity_repair/1},
      {"ast_integrity_repair", &Autogenesis.AstIntegrityValidator.repair/1},
      # EVERY EVENT HAS A MEMORIES PAGE (owner, Sep 25 2026): a tree that came
      # back without the "after" screen gets one – the event's banner and its
      # memories section. AFTER ast_integrity_repair, so the Plans page
      # (initial_screen) is final when it looks for the event's own section;
      # before the hydration, seed and required-props steps, which then see
      # the new page like any other.
      {"memories_page_repair", &Autogenesis.MemoriesPageRepair.repair/1},
      # AFTER ast_integrity_repair (initial_screen is final, so "is this the
      # entry screen?" is answerable) and after fix_nav_integrity (the nav is
      # in its final shape): PRUNE any vacuous config-home screen — a settings/
      # manage tab with nothing to configure — and auto-inject the AccountCard
      # on real settings screens. Never injects a stub Settings tab.
      {"settings_section_repair", &Autogenesis.SettingsSectionValidator.repair/1},
      {"theme_token_repair", &Autogenesis.ThemeTokenValidator.repair/1},
      {"schedule_repair", &Autogenesis.ScheduleValidator.repair/1},
      {"empty_state_repair", &Autogenesis.EmptyStateValidator.repair/1},
      {"dead_filter_repair", &Autogenesis.DeadFilterRepair.repair/1},
      {"calendar_date_repair", &Autogenesis.CalendarDateRepair.repair/1},
      # A collection field a date picker writes into must be DECLARED a date.
      # Structural evidence only (picker → field), and only upgrades "text".
      {"schema_date_repair", &Autogenesis.SchemaDateRepair.repair/1},
      {"map_marker_repair", &Autogenesis.MapMarkerRepair.repair/1},
      {"news_link_repair", &Autogenesis.NewsLinkRepair.repair/1},
      {"scalar_stat_repair", &Autogenesis.ScalarStatRepair.repair/1},
      {"derived_spec_repair", &Autogenesis.DerivedSpecRepair.repair/1},
      # A list-producing derived key read as a single record ($state.k.field):
      # chain it into array_first and repoint the reads. Runs with the other
      # derived repairs, before the binding validators see the tree.
      {"derived_shape_repair", &Autogenesis.DerivedShapeRepair.repair/1},
      # LIST-USED-AS-BOOLEAN (derived_shape_repair's cousin — that one fixes a
      # list read as a RECORD, this one fixes a list read as a BOOLEAN): a
      # Match on "$state.<list>" with true/false cases can never match (the
      # value stringifies as a list), and a bare/negated list term in
      # only_if/when/condition collapses to the constant "0" in the expression
      # injector — !always-true, the inverted-reminder bug. Both reroute
      # through a synthesized array_count (+ an any_of boolean for Match).
      {"list_boolean_repair", &Autogenesis.ListBooleanRepair.repair/1},
      # A join onto a GROUPED series must match on "label" — the grouping key
      # is emitted under that name, never under the field it grouped by.
      {"grouped_lookup_key_repair", &Autogenesis.AstRepair.Bindings.grouped_lookup_key_repair/1},
      # A list bound to an INTERMEDIATE link of a row-enriching derived chain
      # while its template reads a field only the chain's END adds ($item.tone
      # on "roster" when "roster_tone" enriches roster): rebind to the end —
      # identical rows, superset of fields, zero intent required.
      {"rebind_enriched_data_sources", &Autogenesis.AstRepair.Forms.rebind_enriched_data_sources/1},
      {"propagate_own_only", &Autogenesis.AstRepair.Forms.propagate_own_only/1},
      # An owner_only-gated action can only ever succeed for the owner — a
      # pure control firing it is a dead button for every other viewer.
      {"propagate_owner_only_visibility", &Autogenesis.AstRepair.Forms.propagate_owner_only_visibility/1},
      {"prune_redundant_refresh", &Autogenesis.AstRepair.Forms.prune_redundant_refresh/1},
      # Two persistent controls firing the SAME action on one screen. The Fab
      # loses: a header/body control is anchored to the content it acts on,
      # the Fab floats over it.
      {"drop_duplicate_fab", &Autogenesis.AstRepair.Forms.drop_duplicate_fab/1},
      {"swap_handbuilt_scoreboards", &Autogenesis.AstRepair.Forms.swap_handbuilt_scoreboards/1},
      # AFTER prune_redundant_refresh, so the query this adds can't be pruned
      # as a duplicate of one it just removed: a collection that is written and
      # rendered but never collection_query'd on mount gets its load_<name>.
      # Without it the view is empty for every viewer until someone writes.
      {"collection_hydration_repair", &Autogenesis.CollectionHydrationRepair.repair/1},
      # SKELETON §1: a page with a bring list and no "claims" pointer gets one
      # inferred from the tree. AFTER collection_hydration_repair so a
      # collection-backed claim list is already declared and queried by the
      # time we look at it.
      {"claims_repair", &Autogenesis.ClaimsRepair.repair/1},
      # COMPONENT-CONTRACT-PLAN §3b: the "poll" pointer is a LIST of votes. A
      # single vote written the old way (a map) becomes a one-entry list, and
      # a place lock-in that does not say which vote it settles names the one
      # vote that settles the place. Both have exactly one right answer.
      {"poll_list_repair", &Autogenesis.Poll.repair/1},
      # SEED-PLAN: participation baked into a page is a DEMO, and a clone is
      # somebody's event minutes before they share it. Blanks the claimed-by,
      # drops the rows a person would have authored, empties what a page
      # DECLARES as demo. AFTER claims_repair so a pointer inferred moments ago
      # is already there to be read — a page that only just acquired one should
      # ship unclaimed in the same pass, not one evolve later.
      {"seed_strip", &Autogenesis.SeedStrip.repair/1},
      # LATE, after every step that can synthesize a new $local bind
      # (normalize_form_draft_binds, synthesize_* …): declare each referenced
      # $local key in the top-level "local" map with a type-appropriate empty.
      {"local_default_repair", &Autogenesis.LocalDefaultRepair.repair/1},
      # A ternary in a display prop ("$o.paid ? 'Paid' : 'Mark Paid'") becomes a
      # Match on the same boolean. The most expensive habit the model has — one
      # build spent a whole fix_code pass on five at once — and the conversion
      # carries no intent, so it should never cost a round trip.
      {"ternary_match_repair", &Autogenesis.TernaryMatchRepair.repair/1},
      # LATE, after managed_list_repair / collection_hydration_repair have had
      # their chance to synthesize a data_source: a node still missing a
      # required prop gets it filled from the AST, or — if it is decorative and
      # already renders as nothing — removed. required_props has no repair and
      # is not a shippable category, so a miss on a decorative node could take
      # the whole build down with it (build 392, AvatarGroup/avatars).
      {"required_props_repair", &Autogenesis.RequiredPropsRepair.repair/1},
      # TYPOGRAPHY: the model favors the em dash (U+2014); normalize it to an en
      # dash (U+2013) in every human-readable string so no LLM-generated build
      # or edit ever surfaces one. Runs LAST-but-one so copy synthesized by
      # earlier repairs (toast messages, empty-state text, …) is normalized too.
      # Values only — object keys, bindings, action_ids and expressions never
      # contain an em dash, so the fix has exactly one correct answer and is
      # idempotent.
      # A stat row whose tones are all-distinct is cycling a palette, not
      # encoding status — four stats are not four statuses. Drops the tone on
      # every item that does not actually speak status, so the row falls back to
      # one accent and the numbers carry the row. Cosmetic and idempotent, so it
      # sits late, beside the other normalizers; it must run AFTER prop_enum_repair
      # (which snaps tone spellings) or a misspelled tone reads as its own value
      # and fakes the all-distinct signature.
      {"stat_tone_repair", &Autogenesis.StatToneRepair.repair/1},
      # EVENTS PIVOT: guest-safe actions on role-less apps get the visitor
      # whitelist (guests can now reach every link build); LATE, after
      # hoist_action_authorization and every step that synthesizes actions, so
      # it classifies the final action shapes.
      {"visitor_gate_repair", &Autogenesis.VisitorGateRepair.repair/1},
      # ...and own_only propagation AGAIN, now that the gate has opened row
      # ops to guests: the executor holds an open single-row op to the guest's
      # own rows (the guest default), so the control fired for each row has to
      # hide on everybody else's (walk, Journey 34 – Remove on every packing
      # line). The early pass above only sees an authored own_only. Idempotent.
      {"propagate_guest_own_only", &Autogenesis.AstRepair.Forms.propagate_own_only/1},
      # Every confirm says in its button's colour whether the tap destroys:
      # "danger" when its action removes or clears, the event's accent
      # otherwise. LATE, beside the visitor gate, so it reads the final action
      # shapes.
      {"confirm_tone_repair", &Autogenesis.ConfirmToneRepair.repair/1},
      # A Countdown anchored to a stale-year seed date (the model's "october
      # 19" → 2024) rolls forward to the next future occurrence.
      {"stale_date_repair", &Autogenesis.StaleDateRepair.repair/1},
      # A key seeded with the BARE $event_date anchor and rendered by the page
      # is a second copy of the event's own day: seeds expand once and nothing
      # rewrites them, so moving the event moves the rail, the .ics, the card
      # and the notice, and leaves the page's date line behind. Rebinds the
      # reads to $context.event.date and drops the seed. AFTER stale_date_repair
      # on purpose — that one deliberately passes macros through, so the two
      # never see the same value.
      {"event_day_repair", &Autogenesis.EventDayRepair.repair/1},
      {"normalize_typography", &normalize_typography/1},
      # LAST: persistent node identity — every UI node leaves the pipeline with
      # a "nid" (missing ones stamped; existing ones never churn). Runs after
      # every structural repair so freshly created nodes get ids too.
      {"node_identity_stamp", &Autogenesis.NodeIdentity.stamp/1}
    ]
  end

  # A repair must never crash the build pipeline — if one raises on an odd AST,
  # log WHICH step raised (name + first stack frames — an anonymous skip is a
  # silently-disabled repair, and its whole class comes back as fix_code
  # retries) and pass the AST through untouched (validation still catches the
  # real problem and routes to fix_code).
  defp safe(ast, step, fun) do
    fun.(ast)
  rescue
    e ->
      Logger.warning(
        "AstRepair step '#{step}' raised, skipping: " <>
          Exception.format_banner(:error, e) <>
          " | " <> format_trace(__STACKTRACE__)
      )

      ast
  end

  defp format_trace(stacktrace) do
    stacktrace
    |> Enum.take(3)
    |> Enum.map_join(" <- ", &Exception.format_stacktrace_entry/1)
  end
end
