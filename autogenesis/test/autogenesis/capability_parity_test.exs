defmodule Autogenesis.CapabilityParityTest do
  @moduledoc """
  Build-time guard against cross-surface capability drift.

  The CapabilityRegistry moduledoc promises that `test/.../parity_test.exs`
  turns "valid but silently broken" drift into a loud, build-time failure — but
  no such test existed, which is how a server-only `score_picks` derivation and
  four unregistered components shipped unnoticed. This is that test.

  It asserts two directions that actually matter:

    1. Every derivation the CLIENT is expected to compute (everything except the
       explicitly server-only kinds) has a `case` in the Dart engine. This is
       the historical failure mode — a derivation in the registry/server/prompt
       but absent from the Dart engine renders blank on any client-only path.
    2. Every component type the validators will admit is actually rendered by
       the Dart renderer (no allowlisted-but-unpainted components).

  The reverse direction (Dart kinds unknown to the registry) is intentionally
  NOT tested here: the engine file mixes the derivation switch with unrelated
  comparison/aggregation switches (`eq`, `gt`, `avg`, …), so a whole-file scan
  can't cleanly isolate derivation `from` kinds.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{
    ActionShapeValidator,
    AstRepair,
    CapabilityRegistry,
    ComponentReference,
    ComponentTypeValidator,
    RequiredPropsValidator
  }

  @executor Path.expand("../../lib/autogenesis/action_executor.ex", __DIR__)

  @dart_engine Path.expand(
                 "../../../autogenesis_frontend/lib/services/build_channel_service.dart",
                 __DIR__
               )
  @dart_renderer Path.expand(
                   "../../../autogenesis_frontend/lib/renderer/ast_renderer.dart",
                   __DIR__
                 )

  if File.exists?(@dart_engine) and File.exists?(@dart_renderer) do
    @engine_src Autogenesis.SourceText.read!(@dart_engine)
    @renderer_src Autogenesis.SourceText.read!(@dart_renderer)

    defp cases(src, char_class) do
      Regex.scan(~r/case\s+'(#{char_class}+)'\s*:/, src)
      |> MapSet.new(fn [_, k] -> k end)
    end

    # RESERVED INTENTS A PAGE MAY AUTHOR. `__poll_lock__` is the first: a
    # generated control names it as its own action_id, AstIntegrityValidator
    # lets the reference through because CapabilityRegistry declares it, and
    # the renderer routes it because the Dart set contains it. Three lists,
    # one vocabulary — and the failure if they part is the worst shape there
    # is, a control that validates, ships, and does nothing when tapped.
    #
    # The Elixir list is deliberately the NARROW one: it is what a page may
    # author, while the Dart set also holds every intent the renderer fires
    # off a platform component. So the assertion is containment, not equality.
    @dart_intents Path.expand("../../../autogenesis_frontend/lib/ui/platform_intents.dart", __DIR__)

    if File.exists?(@dart_intents) do
      @intents_src Autogenesis.SourceText.read!(@dart_intents)

      test "every authorable platform intent is routed by the client" do
        listed =
          Regex.scan(~r/'(__[a-z0-9_]+__)'/, @intents_src)
          |> MapSet.new(fn [_, k] -> k end)

        missing =
          CapabilityRegistry.authorable_intents()
          |> Enum.reject(&MapSet.member?(listed, &1))

        assert missing == [],
               "a page may author #{inspect(missing)} and the renderer has no case for it — " <>
                 "the control would validate, ship, and do nothing when tapped"
      end

      test "and each one is handled, not merely named" do
        # kPlatformIntents gates the guest screen; the `case` is what actually
        # runs. A name in the set with no case is the same dead tap.
        handled =
          Regex.scan(~r/case\s+'(__[a-z0-9_]+__)'\s*:/, @intents_src)
          |> MapSet.new(fn [_, k] -> k end)

        unhandled =
          CapabilityRegistry.authorable_intents()
          |> Enum.reject(&MapSet.member?(handled, &1))

        assert unhandled == [], "no handler branch for #{inspect(unhandled)}"
      end
    end

    test "every client-expected derivation is implemented in the Dart engine" do
      dart = cases(@engine_src, "[a-z0-9_]")

      missing =
        CapabilityRegistry.client_derivations()
        |> Enum.reject(&MapSet.member?(dart, &1))
        |> Enum.sort()

      assert missing == [],
             """
             Derivation kinds in CapabilityRegistry but MISSING from the Dart engine
             (autogenesis_frontend/lib/services/build_channel_service.dart). They only
             render when the server ships a precomputed value, and break on any
             client-only path:

                 #{inspect(missing)}

             Fix by EITHER implementing the `case '<kind>':` in the Dart switch, OR —
             if it must stay server-authoritative (e.g. identity scoping like `mine`) —
             adding it to CapabilityRegistry @server_only_derivations with a reason.
             """
    end

    test "every allowlisted component type is rendered by the Dart renderer" do
      rendered = cases(@renderer_src, "[A-Za-z0-9_]")

      missing =
        ComponentTypeValidator.valid_components()
        |> Enum.reject(&MapSet.member?(rendered, &1))
        |> Enum.sort()

      assert missing == [],
             """
             Component types admitted by ComponentTypeValidator with NO renderer
             `case` (generation can emit them; they render as nothing):

                 #{inspect(missing)}

             Add the case to ast_renderer.dart, or remove the type from
             @valid_components.
             """
    end
  else
    @tag :skip
    test "capability parity (frontend Dart sources not present in this checkout)" do
      assert true
    end
  end

  # ==========================================================================
  # REQUIRED-PROPS PARITY  (pure Elixir — runs in every checkout)
  # ==========================================================================
  # ComponentReference is what the PROMPT teaches. RequiredPropsValidator is
  # what REJECTS a build. They are two hand-maintained tables with no link
  # between them, and they drifted: the registry listed every ReactionBar prop
  # as optional while the validator demanded "reactions", so a ReactionBar built
  # exactly as taught was rejected and cost a fix_code round-trip.
  #
  # Two directions, deliberately different strictness:
  #
  #   1. CONTRADICTION — the validator requires a prop the registry calls
  #      optional. Always a bug: the model cannot satisfy a rule it was never
  #      given. Hard failure, no allowlist, no exceptions.
  #
  #   2. UNDER-ENFORCEMENT — a registry-required prop the validator ignores.
  #      Milder (it ships a blank component instead of rejecting a good one),
  #      and enforcing the whole backlog at once would spike first-pass
  #      rejections — which is exactly the traffic that gets builds killed when
  #      the fix lane fails. So the KNOWN set is pinned. Adding a new required
  #      prop to the registry without either enforcing it or pinning it here
  #      fails this test, which is the point.
  # ==========================================================================

  # CommentThread: newly registered in ComponentReference (it rendered and
  # validated for months while the prompt never mentioned it — see the
  # registration-parity test below). Its "data_source" is genuinely required,
  # exactly like ChatThread's, and the one-line follow-up is to add
  #   "CommentThread" => ["data_source"],
  # to RequiredPropsValidator @required_props next to ChatThread and delete it
  # from this list. Pinned rather than silently enforced so that change lands
  # as a deliberate, reviewable gate.
  #
  # Chart came OFF this list when the four series consumers (Chart, Leaderboard,
  # Funnel, Sparkline) moved from a required "data_source" to the either-or
  # <data_source|source>: inline aggregation is now the preferred spelling, so
  # neither prop is required alone and the PAIR is enforced — by check_either_or
  # rather than by @required_props. That is a real gate, not a gap, which is why
  # the pin is deleted rather than moved.
  @known_unenforced ~w(AirQualityCard CommentThread MarketCard OpenSign
                       QRCode Rating Reviews Slider StandingsTable
                       StatusFlow Stepper VoiceNote Waitlist)

  test "the validator never requires a prop the registry calls optional" do
    contradictions =
      RequiredPropsValidator.required_props()
      |> Enum.map(fn {name, required} ->
        registry = ComponentReference.required_props(name)
        {name, Enum.sort(Enum.reject(required, &(&1 in registry)))}
      end)
      |> Enum.reject(fn {_name, extra} -> extra == [] end)
      |> Enum.sort()

    assert contradictions == [],
           """
           RequiredPropsValidator demands props that ComponentReference marks
           OPTIONAL. The generated prop table is the model's source of truth, so
           these are props a correctly-built component will be rejected for:

               #{inspect(contradictions)}

           Fix by EITHER adding the prop to the component's required list in
           ComponentReference (so the prompt teaches it), OR dropping it from
           RequiredPropsValidator @required_props. Never leave them disagreeing.
           """
  end

  test "every registry-required prop is enforced, or pinned as a known gap" do
    enforced = RequiredPropsValidator.required_props()

    unenforced =
      ComponentReference.component_names()
      |> Enum.filter(fn name ->
        registry = ComponentReference.required_props(name)
        registry != [] and Enum.any?(registry, &(&1 not in Map.get(enforced, name, [])))
      end)
      |> Enum.sort()

    assert unenforced == Enum.sort(@known_unenforced),
           """
           The set of registry-required props NOT enforced by RequiredPropsValidator
           changed.

               now:      #{inspect(unenforced)}
               expected: #{inspect(Enum.sort(@known_unenforced))}

           If you ADDED a required prop to ComponentReference: either add it to
           RequiredPropsValidator @required_props (preferred — it becomes a real
           gate), or add the component to @known_unenforced here with a reason.

           If you ENFORCED one of the pinned components: delete it from
           @known_unenforced. Shrinking this list is the goal.
           """
  end

  # ==========================================================================
  # COMPONENT REGISTRATION PARITY  (ComponentTypeValidator <-> ComponentReference)
  # ==========================================================================
  # ComponentTypeValidator decides what generation is ALLOWED to emit.
  # ComponentReference decides what the prompt TELLS the model exists. The two
  # tests above compare ComponentReference against the Dart renderer and against
  # RequiredPropsValidator — but nothing compared it against the admission list,
  # and CommentThread and StatusButton fell straight through that hole: both
  # render, both validate, and the model was never told either existed. A
  # component nobody is taught is a component nobody uses.
  #
  # Both directions are hard failures, and neither has an allowlist:
  #   • admitted but untaught  -> dead capability, silently unreachable
  #   • taught but not admitted -> the model is invited to emit a type its own
  #     validator will reject, costing a guaranteed fix_code round-trip
  # ==========================================================================

  test "the admission list and the prompt's component catalog agree exactly" do
    admitted = MapSet.new(ComponentTypeValidator.valid_components())
    taught = MapSet.new(ComponentReference.component_names())

    untaught = admitted |> MapSet.difference(taught) |> Enum.sort()
    unadmitted = taught |> MapSet.difference(admitted) |> Enum.sort()

    assert {untaught, unadmitted} == {[], []},
           """
           ComponentTypeValidator and ComponentReference disagree.

           ADMITTED but NOT TAUGHT (renders + validates, model never told):
               #{inspect(untaught)}

           TAUGHT but NOT ADMITTED (model invited to emit a rejected type):
               #{inspect(unadmitted)}

           Fix by adding the component to ComponentReference @components with its
           real prop list (preferred — it becomes reachable), or by removing it
           from ComponentTypeValidator @valid_components if it is genuinely dead.
           """
  end

  # ==========================================================================
  # ACTION SHAPE PARITY  (ActionShapeValidator <-> action_executor.ex)
  # ==========================================================================
  # ActionShapeValidator exists to convert the executor's unmatched-clause
  # NO-OP into a build-time error. That only works while its @required table
  # actually mirrors the clause heads — and it had drifted on six types
  # (array_filter_to/array_count_where missing "source", array_update and
  # collection_update missing "update_payload", and collection_set_field /
  # transfer / secret_assign / pick_winner missing "collection" entirely).
  # Each one validated clean, hit the fallback clause, logged a warning nobody
  # reads, and returned state unchanged: the dead button, shipped.
  #
  # So derive the truth from the source instead of hand-maintaining it. For
  # each type, take every do_execute clause head, and require the INTERSECTION
  # of their destructured keys — a key present in EVERY clause is needed no
  # matter which one would have matched. (Keys that differ BETWEEN clauses are
  # either-or discriminators and belong in @either_or; see array_remove.)
  #
  # Only the under-requiring direction is asserted. The validator is
  # deliberately STRICTER than the clause head in places — navigate/screen,
  # void_order/lines+stock, react/post_id+emoji, cooldown_gate/window+key and
  # array_apply_field/a+b are read via action["..."] in the body and are
  # semantically required — and that is correct, not drift.
  # ==========================================================================

  # Keys the executor destructures but AstRepair guarantees before validation
  # ever runs, so requiring them in the validator would be dead code.
  @repair_guaranteed %{
    # ast_repair.ex normalize_action_shapes: Map.put_new("on_true", []) /
    # Map.put_new("on_false", []) — a conditional always reaches the executor
    # with both branches present.
    "conditional" => ~w(on_true on_false)
  }

  if File.exists?(@executor) do
    @executor_src Autogenesis.SourceText.read!(@executor)

    test "every key the executor pattern-matches is required by ActionShapeValidator" do
      required = ActionShapeValidator.required_keys()
      either_or = ActionShapeValidator.either_or_keys()

      gaps =
        @executor_src
        |> clause_heads()
        |> Enum.map(fn {type, key_sets} ->
          # A key in EVERY clause is unconditionally needed.
          needed = key_sets |> Enum.reduce(&MapSet.intersection/2)

          covered =
            MapSet.new(Map.get(required, type, []))
            |> MapSet.union(MapSet.new(Map.get(@repair_guaranteed, type, [])))
            |> MapSet.union(
              either_or
              |> Map.get(type, [])
              |> Enum.flat_map(& &1)
              |> MapSet.new()
            )

          {type, needed |> MapSet.difference(covered) |> Enum.sort()}
        end)
        |> Enum.reject(fn {_type, missing} -> missing == [] end)
        |> Enum.sort()

      assert gaps == [],
             """
             ActionShapeValidator @required asks for LESS than action_executor.ex
             pattern-matches. An action missing one of these keys passes every
             validator, matches no do_execute clause, hits the logged-no-op
             fallback, and ships as a button that silently does nothing:

                 #{inspect(gaps, pretty: true)}

             Fix by adding the key to @required (or to @either_or if a sibling
             clause accepts a different discriminator, as array_remove does with
             match_value | payload). If AstRepair already guarantees the key,
             pin it in @repair_guaranteed above with the repair step named.
             """
    end

    test "every action type the executor implements is in the CapabilityRegistry" do
      implemented = @executor_src |> clause_heads() |> Map.keys() |> MapSet.new()
      registered = MapSet.new(CapabilityRegistry.actions())

      unregistered = implemented |> MapSet.difference(registered) |> Enum.sort()
      unimplemented = registered |> MapSet.difference(implemented) |> Enum.sort()

      assert {unregistered, unimplemented} == {[], []},
             """
             CapabilityRegistry @actions and action_executor.ex disagree.

             IMPLEMENTED but UNREGISTERED (works, but the validator rejects it
             and the prompt never teaches it):
                 #{inspect(unregistered)}

             REGISTERED but UNIMPLEMENTED (the model is taught an action that
             silently no-ops at runtime — the worst failure this platform has):
                 #{inspect(unimplemented)}
             """
    end

    # ------------------------------------------------------------------
    # @either_or, derived — the other half of the shape table
    # ------------------------------------------------------------------
    # @required is derived from the source; @either_or was not, and rested
    # entirely on the prose beside it. That is the weaker half of the same
    # guarantee: a type whose clauses accept EITHER of two discriminators
    # no-ops in exactly the same way when an AST carries neither, and the
    # validator only catches it if somebody remembered to write the group down.
    #
    # When a type has several do_execute clauses, the keys that differ BETWEEN
    # them ARE the discriminator set, by construction — differing is what makes
    # one clause match instead of another. So the group is derivable after all.
    #
    # Two clause pairs are NOT alternations and must not be read as one:
    #
    #   spend  — %{target, match_key, field} and %{target}: a specialization
    #            (the per-member bank) plus a fallback (the scalar pool). The
    #            general clause matches whenever the specific one doesn't, so
    #            supplying neither key is a real, working intent.
    #   notify — one clause matches on the STATE argument (on_mount), not on the
    #            action, and clause_heads/1 scans the whole head, so it
    #            attributes "on_mount" to the action.
    #
    # Both fall out of one structural rule rather than a hand-kept exemption
    # list: if either clause's key set is a SUBSET of the other's, the pair is
    # nesting, not alternation. Every genuine discriminator pair is disjoint
    # outside its shared core. Keeping this a rule means a new specialization
    # clause needs no test edit — and a new alternation cannot quietly earn an
    # exemption entry.
    test "@either_or matches the executor's multi-clause discriminators" do
      either_or = ActionShapeValidator.either_or_keys()

      pairs =
        @executor_src
        |> clause_heads()
        |> Enum.filter(fn {_type, sets} -> length(sets) > 1 end)
        |> Enum.reject(fn {_type, sets} ->
          Enum.any?(for a <- sets, b <- sets, a != b, do: MapSet.subset?(a, b))
        end)

      {unguarded, phantom} =
        Enum.reduce(pairs, {[], []}, fn {type, sets}, {ung, ph} ->
          discriminators =
            MapSet.difference(
              Enum.reduce(sets, &MapSet.union/2),
              Enum.reduce(sets, &MapSet.intersection/2)
            )

          declared =
            either_or |> Map.get(type, []) |> Enum.flat_map(& &1) |> MapSet.new()

          {
            case MapSet.difference(discriminators, declared) |> Enum.sort() do
              [] -> ung
              missing -> [{type, missing} | ung]
            end,
            case MapSet.difference(declared, discriminators) |> Enum.sort() do
              [] -> ph
              extra -> [{type, extra} | ph]
            end
          }
        end)

      assert {Enum.sort(unguarded), Enum.sort(phantom)} == {[], []},
             """
             ActionShapeValidator @either_or and action_executor.ex disagree
             about which keys discriminate between clauses.

             UNGUARDED — the executor switches on these, @either_or does not
             list them. An AST carrying NONE of the group passes validation,
             matches no clause, and hits the logged no-op: the dead button.
                 #{inspect(unguarded, pretty: true)}

             PHANTOM — @either_or offers these as alternatives but no clause
             head accepts them. An author who supplies only a phantom key
             satisfies the validator and still matches nothing — the same
             silent failure, arrived at from the other direction.
                 #{inspect(phantom, pretty: true)}

             Fix in @either_or. If a new clause is a SPECIALIZATION of another
             (its keys a superset, the general clause still matching without
             them), this test already skips it — no entry needed.
             """
    end

    # Alternations that live in a clause BODY rather than in the heads —
    # `action["a"] || action["b"]` — are invisible to the check above, and are
    # where the remaining @either_or entries come from: scroll_to's
    # anchor|target, and member|member_id, which all six mediated member actions
    # reach through member_ref/2.
    #
    # Most of these pairs are NOT either-or. They are optional spellings where
    # neither key is required (amount|by, memo|note, tone|variant), or a payload
    # fallback that makes a bare action legitimate — open_url's url|payload is
    # deliberately absent from @either_or because build_channel puts the dispatch
    # payload on the action before executing, and a shipped template relies on it.
    #
    # So this cannot assert a rule; it PINS the set. A new pair fails the test and
    # forces one decision: spelling alias, or discriminator that needs a group?
    # That decision was previously made by whoever happened to notice, which is
    # how the prose-only half stayed unverified for so long.
    #
    # Honest limit: it sees only the `||` spelling. notify_contact chooses
    # to_token vs email in a `cond`, and schedule_once reads action_id and "do"
    # independently — neither appears here, and both still rest on their comments.
    @body_alternations [
      ~w(amount by),
      ~w(amount cost),
      ~w(anchor target),
      ~w(channel channel_hint),
      ~w(clear_bind clear_binds),
      ~w(from from_date),
      ~w(from payload),
      ~w(member member_id),
      ~w(memo note),
      ~w(message text),
      ~w(on_fire on_fire_actions),
      ~w(payload to),
      ~w(payload url),
      ~w(payload_data share_payload),
      ~w(tone variant)
    ]

    test "no new `action[a] || action[b]` alternation appears unreviewed" do
      found =
        ~r/action\["([a-z_]+)"\]\s*\|\|\s*action\["([a-z_]+)"\]/
        |> Regex.scan(@executor_src)
        |> Enum.map(fn [_, a, b] -> Enum.sort([a, b]) end)
        |> Enum.uniq()
        |> Enum.sort()

      assert found == Enum.sort(@body_alternations),
             """
             The set of body-level `action["a"] || action["b"]` alternations in
             action_executor.ex changed.

                 added:   #{inspect(found -- @body_alternations)}
                 removed: #{inspect(@body_alternations -- found)}

             For each ADDED pair, decide which it is:

               * a spelling alias, where neither key is required and the action
                 still does something sensible with neither — pin it in
                 @body_alternations and move on;

               * a DISCRIMINATOR, where the action silently no-ops unless one of
                 the two is present — add an @either_or group in
                 ActionShapeValidator, then pin it here.

             REMOVED pairs mean the executor stopped accepting a spelling the
             validator may still advertise. Check @either_or before unpinning.
             """
    end
  else
    @tag :skip
    test "action shape parity (action_executor.ex not found)" do
      assert true
    end
  end

  # Parse `defp do_execute(%{"type" => "x", "k" => v, ...} = action, ...) do`
  # into %{type => [MapSet of destructured keys, one per clause]}. The clause
  # head is everything up to the first `) do`; keys are every `"name" =>` in it.
  defp clause_heads(src) do
    src
    |> String.split("defp do_execute(")
    |> Enum.drop(1)
    |> Enum.reduce(%{}, fn chunk, acc ->
      head = chunk |> String.split(") do", parts: 2) |> List.first()

      case Regex.run(~r/"type"\s*=>\s*"([a-z_]+)"/, head) do
        [_, type] ->
          keys =
            ~r/"([a-z_]+)"\s*=>/
            |> Regex.scan(head)
            |> MapSet.new(fn [_, k] -> k end)
            |> MapSet.delete("type")

          Map.update(acc, type, [keys], &[keys | &1])

        _ ->
          acc
      end
    end)
  end
  # ==================================================================
  # ICON VOCABULARY — one list, three consumers
  # ==================================================================
  # The prompt advertised a set, the renderer resolved a set, and
  # ThemeTokenValidator kept a THIRD hand-maintained set that decided what
  # repair would delete. They drifted in both directions: a dozen names the
  # model was explicitly told to use (inventory, stock, store, market, …) were
  # missing from the repair set, so repair_icon/1 stripped them and the app
  # rendered a blank dot — a bug no validator could report, because repair runs
  # first. @icons now derives from ComponentReference; these guard both edges.

  if File.exists?(@dart_renderer) do
    # Only _iconData's own switch — the renderer has many unrelated `case`
    # statements, and scanning the whole file would pass on a coincidence.
    defp icon_table_cases do
      @renderer_src
      |> String.split("IconData _iconData(String name) {", parts: 2)
      |> List.last()
      |> String.split(~r/\n  \}/, parts: 2)
      |> List.first()
      |> then(&Regex.scan(~r/case\s+'([a-zA-Z0-9_-]+)'\s*:/, &1))
      |> MapSet.new(fn [_, k] -> k end)
    end

    test "every advertised icon name actually resolves in the renderer" do
      table = icon_table_cases()

      missing =
        ComponentReference.icon_names()
        |> Enum.reject(&MapSet.member?(table, &1))
        |> Enum.sort()

      assert missing == [],
             """
             ComponentReference advertises icon names the renderer's _iconData
             does not resolve, so the model will be told to use them and they
             will render as a neutral dot:

               #{Enum.join(missing, ", ")}

             Either add a `case` to _iconData in ast_renderer.dart, or drop the
             name from @icon_names.
             """
    end

    # THE OTHER DIRECTION, which went untested and drifted a second time. The
    # renderer resolved crown / winner / champion / rocket / target / goal /
    # bulb / idea / lightbulb / briefcase / work / portfolio / launch / log /
    # arrow_right that @icon_names never listed — and because repair_icon/1
    # DELETES any name outside that list, the platform stripped icons its own
    # renderer paints perfectly. Unadvertised is not harmless here; it is
    # actively destructive.
    test "every icon the renderer resolves is advertised" do
      advertised = MapSet.new(ComponentReference.icon_names())

      unadvertised =
        icon_table_cases()
        |> Enum.reject(&MapSet.member?(advertised, &1))
        |> Enum.sort()

      assert unadvertised == [],
             """
             The renderer's _iconData resolves icon names @icon_names does not
             list. The model is never told they exist, and repair_icon/1 DELETES
             them on sight — so the renderer's own capability is unreachable:

               #{Enum.join(unadvertised, ", ")}

             Add them to ComponentReference.@icon_names. Widening the vocabulary
             is the cheap direction; there is no reason to resolve a glyph the
             platform then refuses to let anyone ask for.
             """
    end
  end

  test "the icon repair set is exactly the advertised vocabulary" do
    advertised = MapSet.new(ComponentReference.icon_names())
    known = Autogenesis.ThemeTokenValidator.icon_set()

    assert MapSet.equal?(advertised, known),
           """
           ThemeTokenValidator's known-icon set has diverged from the icon
           vocabulary the prompt advertises. repair_icon/1 DELETES any name it
           does not know, so a name in the prompt but not in that set is an
           icon the model is told to use and the platform then silently
           removes.

           advertised but unknown to repair: #{inspect(MapSet.difference(advertised, known) |> Enum.sort())}
           known to repair but unadvertised: #{inspect(MapSet.difference(known, advertised) |> Enum.sort())}
           """
  end

  test "every icon synonym points at a name the vocabulary actually contains" do
    known = Autogenesis.ThemeTokenValidator.icon_set()

    dangling =
      Autogenesis.ThemeTokenValidator.icon_synonyms()
      |> Enum.reject(fn {_from, to} ->
        # A snake_case target must exist in the vocabulary. Emoji targets are
        # deliberate (an expressive Material name with no glyph keeps its
        # meaning as "🔥") and are not vocabulary members.
        MapSet.member?(known, to) or not String.match?(to, ~r/^[a-z_-]+$/)
      end)
      |> Enum.sort()

    assert dangling == [],
           "Icon synonyms resolve to names that are not in the vocabulary " <>
             "(so the misfire is 'fixed' into another unknown, which repair then drops): " <>
             inspect(dangling)
  end

  # ==================================================================
  # VALIDATOR SUITE — no validator may exist without a lane
  # ==================================================================
  # The battery used to be written out by hand in TWO places (AI.finalize_ast
  # and TargetedEdit.validation_error_set) and they had already drifted:
  # DerivationKindValidator ran on the generation lane and nowhere else, so a
  # targeted edit could introduce an unknown derivation `from` and ship it.
  # Both lanes now read Autogenesis.ValidatorSuite; this catches the next one
  # written but never registered.

  # Modules that legitimately expose validate/1 yet belong to no lane.
  @suite_exempt [
    # Repair-only: wired into AstRepair as empty_state_repair. Its validate/1
    # exists for the repair to consult, not as a gate.
    Autogenesis.EmptyStateValidator
  ]

  test "every validator module is registered in the ValidatorSuite" do
    registered =
      Autogenesis.ValidatorSuite.suite()
      |> Enum.flat_map(fn {_cat, members} -> Enum.map(members, fn {mod, _fun} -> mod end) end)
      |> MapSet.new()

    unregistered =
      Path.expand("../../lib/autogenesis", __DIR__)
      |> Path.join("*_validator.ex")
      |> Path.wildcard()
      |> Enum.map(fn path ->
        path
        |> Path.basename(".ex")
        |> Macro.camelize()
        |> then(&Module.concat(Autogenesis, &1))
      end)
      |> Enum.reject(&(&1 in @suite_exempt or MapSet.member?(registered, &1)))
      |> Enum.sort()

    assert unregistered == [],
           """
           These validator modules are in lib/ but in no lane, so nothing ever
           runs them — the exact state ItemScopeValidator sat in:

             #{Enum.map_join(unregistered, "\n  ", &inspect/1)}

           Add each to Autogenesis.ValidatorSuite's @suite (both lanes pick it
           up), or to @suite_exempt here with the reason.
           """
  end

  test "both validator lanes cover the same modules" do
    from_suite =
      Autogenesis.ValidatorSuite.suite()
      |> Enum.flat_map(fn {_cat, members} -> members end)

    assert length(from_suite) == length(Enum.uniq(from_suite)),
           "A validator is registered twice in ValidatorSuite: #{inspect(from_suite -- Enum.uniq(from_suite))}"

    assert Autogenesis.ValidatorSuite.categories() |> Enum.uniq() ==
             Autogenesis.ValidatorSuite.categories(),
           "Duplicate category in ValidatorSuite — finalize_ast destructures by category and would drop one."
  end

  # ==================================================================
  # EITHER-OR PROP RULES — the model must be TOLD what is enforced
  # ==================================================================
  # RequiredPropsValidator enforces nine "at least one of" rules that used to
  # live only inside it as hand-written `if` blocks. The test above diffs the
  # @required_props MAP, so it could not see them; the prompt renders
  # ComponentReference's props, so the model was not told them. Banner was the
  # component where catalog prose didn't happen to cover the gap — and the
  # catalog also shipped a Banner example with neither `content` nor `title`.
  # ComponentReference.either_or/0 is the single source now.

  test "every either-or prop is a real prop of its component" do
    by_name = Map.new(ComponentReference.components(), fn {n, _g, req, opt} -> {n, req ++ opt} end)

    bogus =
      for {name, {props, _msg}} <- ComponentReference.either_or(),
          known = Map.get(by_name, name, []),
          p <- props,
          p not in known,
          do: "#{name}.#{p}"

    assert Enum.sort(bogus) == [],
           """
           An either-or rule names a prop the component doesn't declare, so the
           rule can never be satisfied by a model reading the catalog:

             #{Enum.join(bogus, ", ")}
           """
  end

  test "the prompt renders every either-or rule the validator enforces" do
    # RETIRED components are exempt, and that exemption is the point of
    # retiring: the rule stays ENFORCED so old builds keep validating, while
    # the component stops being listed to the builder. A model that is never
    # offered CodeBlock cannot violate CodeBlock's either-or. Requiring the
    # rule to reach the catalog would mean either un-retiring the component or
    # dropping a live validator rule, and both are worse than this line.
    block = ComponentReference.reference_block()
    retired = ComponentReference.retired_from_index()

    missing =
      for {name, {props, _msg}} <- ComponentReference.either_or(),
          name not in retired,
          group = "<" <> Enum.join(props, "|") <> ">",
          not String.contains?(block, group),
          do: "#{name}: #{group}"

    assert Enum.sort(missing) == [],
           "These enforced either-or rules never reach the model's catalog: #{inspect(missing)}"
  end

  # ==================================================================
  # TEMPLATE EXEMPLARS — the strongest teaching signal in the system
  # ==================================================================
  # Templates are injected verbatim into the prompt as worked examples, and
  # these models imitate STRUCTURE far more reliably than they obey prose. A
  # template that violates a no-repair validator therefore teaches a guaranteed
  # build failure. Four of them shipped a List whose only delete path was a
  # swipe — undiscoverable, unreachable by keyboard, and rejected by
  # InteractionValidator with no repair — on the commonest archetype there is.
  #
  # Only NO-REPAIR validators are asserted here: a violation a repair would fix
  # before validation is not a lie to the model.

  @templates Path.expand("../../priv/templates", __DIR__)

  test "no shipped template violates a validator that has no repair" do
    failures =
      @templates
      |> Path.join("*.json")
      |> Path.wildcard()
      |> Enum.flat_map(fn path ->
        ast =
          path
          |> Autogenesis.SourceText.read!()
          |> Jason.decode!()
          |> then(fn doc -> Map.get(doc, "ast", doc) end)

        for {label, result} <- [
              {"required_props", RequiredPropsValidator.validate(ast)},
              {"interaction", Autogenesis.InteractionValidator.validate(ast)}
            ],
            {:error, msgs} <- [result],
            msg <- msgs,
            do: "#{Path.basename(path)} [#{label}] #{msg}"
      end)

    assert failures == [],
           """
           Shipped template exemplars violate a no-repair validator. The model
           is shown these as correct, so every imitation costs three fix_code
           passes and then the fallback card:

             #{Enum.join(failures, "\n  ")}
           """
  end

  # ------------------------------------------------------------------
  # DUPLICATE FAB — two always-visible controls firing one action. Nothing
  # rejects it (both nodes are valid, both resolve), so it ships as two
  # identical buttons on one screen. The Fab is the one that goes.
  # ------------------------------------------------------------------

  defp fab_labels(ast) do
    ast
    |> get_in(["screens", "home", "children"])
    |> Enum.filter(&(&1["type"] == "Fab"))
    |> Enum.map(& &1["label"])
  end

  defp home(children), do: %{"screens" => %{"home" => %{"type" => "Page", "children" => children}}}

  test "a Fab duplicating a header action is dropped; the anchored control stays" do
    ast =
      home([
        %{
          "type" => "PageHeader",
          "title" => "Runs",
          "actions" => [%{"action_id" => "go_log", "icon" => "add", "label" => "Log Run"}]
        },
        %{"type" => "Fab", "icon" => "add", "label" => "Log Run", "action_id" => "go_log"}
      ])

    out = AstRepair.repair_all(ast)

    assert fab_labels(out) == []

    assert out |> get_in(["screens", "home", "children"]) |> Enum.any?(&(&1["type"] == "PageHeader")),
           "the Fab is the one that goes — the header action must survive"

    # Idempotence is asserted on THIS step's effect, not on the whole 60-step
    # pipeline: an unrelated non-idempotent step would otherwise fail here and
    # read as a duplicate-Fab bug.
    assert fab_labels(AstRepair.repair_all(out)) == []
  end

  test "a Fab survives when nothing PERSISTENT duplicates it" do
    cases = [
      {"a distinct action",
       %{"type" => "PageHeader", "actions" => [%{"action_id" => "go_settings"}]}},
      # a conditionally-visible control cannot stand in for an always-present one
      {"a gated peer",
       %{
         "type" => "PageHeader",
         "visible_when" => "$state.is_owner",
         "actions" => [%{"action_id" => "go_log"}]
       }},
      # the destination the Fab opens, not a peer of it
      {"a peer behind a modal",
       %{
         "type" => "Modal",
         "id" => "m",
         "children" => [%{"type" => "Button", "label" => "Save", "action_id" => "go_log"}]
       }},
      # repetition is the entire point of a row template
      {"a peer in a row template",
       %{
         "type" => "List",
         "data_source" => "$state.runs",
         "template" => %{"type" => "ListRow", "title" => "$item.name", "action_id" => "go_log"}
       }}
    ]

    for {label, peer} <- cases do
      out =
        home([peer, %{"type" => "Fab", "label" => "New", "action_id" => "go_log"}])
        |> AstRepair.repair_all()

      assert fab_labels(out) == ["New"], "#{label}: Fab dropped without a real duplicate"
    end
  end

  test "two Fabs firing one action keep the first" do
    out =
      home([
        %{"type" => "Fab", "label" => "A", "action_id" => "go_log"},
        %{"type" => "Fab", "label" => "B", "action_id" => "go_log"}
      ])
      |> AstRepair.repair_all()

    assert fab_labels(out) == ["A"]
  end

  test "no shipped template loses a Fab to drop_duplicate_fab" do
    losses =
      @templates
      |> Path.join("*.json")
      |> Path.wildcard()
      |> Enum.flat_map(fn path ->
        ast = path |> Autogenesis.SourceText.read!() |> Jason.decode!() |> then(&Map.get(&1, "ast", &1))
        before = count_fabs(ast)
        after_ = count_fabs(AstRepair.repair_all(ast))
        if after_ < before, do: ["#{Path.basename(path)}: #{before} -> #{after_}"], else: []
      end)

    assert losses == []
  end

  defp count_fabs(node) when is_map(node) do
    self = if node["type"] == "Fab", do: 1, else: 0
    self + (node |> Map.values() |> Enum.map(&count_fabs/1) |> Enum.sum())
  end

  defp count_fabs(list) when is_list(list), do: list |> Enum.map(&count_fabs/1) |> Enum.sum()
  defp count_fabs(_), do: 0

  # ------------------------------------------------------------------
  # THE THREE CLASSES THAT COST A FIX_CODE ROUND TRIP, OR THE BUILD.
  # Each fixture below is a shape observed live in a shipped generation.
  # ------------------------------------------------------------------

  defp first_child(ast), do: ast |> get_in(["screens", "home", "children"]) |> List.first()

  test "a negated compute becomes toggle_boolean instead of a validator error" do
    ast =
      home([%{"type" => "Button", "label" => "Pause", "action_id" => "toggle_sale"}])
      |> Map.put("actions", %{
        "toggle_sale" => %{
          "type" => "compute",
          "target" => "accepting_orders",
          "expression" => "!$state.accepting_orders"
        }
      })

    out = AstRepair.repair_all(ast)

    assert get_in(out, ["actions", "toggle_sale"]) == %{
             "type" => "toggle_boolean",
             "target" => "accepting_orders"
           }

    # The expression tokenizer has no unary "!", which is what made this fatal.
    assert Autogenesis.UiExpressionValidator.validate(out) == :ok
  end

  test "negating a DIFFERENT key becomes a comparison, never a toggle" do
    ast =
      home([])
      |> Map.put("actions", %{
        "close" => %{"type" => "compute", "target" => "is_closed", "expression" => "!$state.open"}
      })

    # No control fires this action, so repair_system_only_guards stamps
    # owner_only on it (a privileged action reachable only over the wire). That
    # guard is not this test's subject — assert the compute rewrite itself.
    repaired = get_in(AstRepair.repair_all(ast), ["actions", "close"])

    assert Map.drop(repaired, ["owner_only"]) == %{
             "type" => "compute",
             "target" => "is_closed",
             "expression" => "$state.open == false"
           }
  end

  test "ternary display props collapse into one Match, false case doubling as default" do
    # Verbatim from a shipped club-fundraiser build: two props, one condition.
    ast =
      home([
        %{
          "type" => "Button",
          "label" => "$o.paid ? 'Paid' : 'Mark Paid'",
          "variant" => "$o.paid ? 'ghost' : 'primary'",
          "action_id" => "mark_paid"
        }
      ])

    m = ast |> AstRepair.repair_all() |> first_child()

    assert m["type"] == "Match"
    assert m["value"] == "$o.paid"
    assert m["cases"]["true"]["label"] == "Paid"
    assert m["cases"]["true"]["variant"] == "ghost"
    assert m["cases"]["false"]["label"] == "Mark Paid"
    assert m["cases"]["false"]["variant"] == "primary"
    # A non-branching prop rides along untouched.
    assert m["cases"]["true"]["action_id"] == "mark_paid"

    # A ternary reads a MISSING flag as false; Match with no default renders
    # nothing. Without this the repair would blank out every unwritten row.
    # NodeIdentity.stamp runs last and mints a distinct nid per node, so the
    # default and the false case are equal in everything a renderer reads. The
    # nids MUST differ — two nodes sharing one nid would collide in edit mode.
    assert Map.drop(m["default"], ["nid"]) == Map.drop(m["cases"]["false"], ["nid"])
    refute m["default"]["nid"] == m["cases"]["false"]["nid"]
  end

  test "a ternary the repair cannot read is left for the validator" do
    for {label, prop} <- [
          {"comparison condition", "$item.qty > 3 ? 'many' : 'few'"},
          {"nested ternary", "$a.x ? 'a' : $a.y ? 'b' : 'c'"},
          {"computed branch", "$a.x ? $a.b + 1 : 'c'"}
        ] do
      node = %{"type" => "Text", "content" => prop}
      out = home([node]) |> AstRepair.repair_all() |> first_child()
      assert out["type"] == "Text", "#{label}: guessed at a shape it cannot read"
    end
  end

  test "a decorative node missing its required prop is pruned, not sent to fix_code" do
    # AvatarGroup/avatars is the exact miss that lost build 392 to the fallback
    # card. The renderer resolves a null avatars to [], so this is already blank
    # space on screen — removing it changes nothing except the build surviving.
    ast = home([%{"type" => "AvatarGroup", "size" => 32}, %{"type" => "Text", "content" => "hi"}])
    out = AstRepair.repair_all(ast)

    assert out |> get_in(["screens", "home", "children"]) |> Enum.map(& &1["type"]) == ["Text"]
    assert RequiredPropsValidator.validate(out) == :ok
  end

  test "an AvatarGroup binds to the app's one people collection rather than dying" do
    ast =
      home([%{"type" => "AvatarGroup"}])
      |> Map.put("state", %{"members" => [], "runs" => []})

    assert first_child(AstRepair.repair_all(ast))["avatars"] == "$state.members"
  end

  test "a Button missing its label is named from its action, not deleted" do
    ast = home([%{"type" => "Button", "action_id" => "add_item", "variant" => "primary"}])
    assert first_child(AstRepair.repair_all(ast))["label"] == "Add Item"
  end

  test "a load-bearing component missing a required prop still reaches fix_code" do
    # The repair must never guess at these — a wrong data_source ships a
    # confidently-broken app, which is worse than the fallback card.
    for type <- ~w(List Form TabView Table NavBar) do
      out = home([%{"type" => type}]) |> AstRepair.repair_all()

      assert match?({:error, _}, RequiredPropsValidator.validate(out)),
             "#{type} was silently repaired instead of being escalated"
    end
  end
end
