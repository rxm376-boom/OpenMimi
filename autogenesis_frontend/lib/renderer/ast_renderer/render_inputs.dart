part of '../ast_renderer.dart';

// Interactive controls and inputs: place, file, image, PDF, counter, matrix, map picker.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

extension _InputBuilders on _RenderNode {

  // ==========================================================================
  // INTERACTIVE
  // ==========================================================================

  Widget _button(BuildContext context) {
    if (!_ownOnlyAllowed(node)) return const SizedBox.shrink();
    final tok = t(context);
    // variant resolves through state so a DERIVED enum works — the
    // active-of-N-buttons pattern: a map_lookup keyed on the active id yields
    // "primary" for the live button and "outlined" for the rest, and the
    // highlight follows the state (build 425 authored exactly this and the
    // raw "$state.…" binding fell through to the default variant, so every
    // button looked identical). A literal has no "$" and passes unchanged;
    // an unknown resolved value hits Variants' own fallback as before.
    final variantRaw = StateResolver.resolveString(node['variant'], state);
    final variant = variantRaw.isEmpty ? null : variantRaw;
    final size = node['size'] as String?;
    final label = StateResolver.resolveString(node['label'], state);
    final actionId = node['action_id'] as String?;
    final payload = _resolvePayload(node['action_payload']);
    final fullWidth = node['full_width'] == true;
    final iconName = node['icon'] as String?;
    // Zero-plumbing modal triggers: "opens_modal":"<id>" / "closes_modal":"<id>"
    // toggle a renderer-owned modal directly, so a button can open or close a
    // Modal (by its "id") with no declared $local bool and no set-true/false
    // action. Composes with action_id (both run on tap).
    final opensModal = (node['opens_modal'] as String?)?.trim();
    final closesModal = (node['closes_modal'] as String?)?.trim();
    final hasModalTrigger =
        (opensModal != null && opensModal.isNotEmpty) ||
        (closesModal != null && closesModal.isNotEmpty);
    final editingLabel =
        EditScope.of(context) &&
        _hostViewer(state) &&
        _stateOwnerKey(node['label']) != null;
    // A button can be disabled by a binding (e.g. until a form is valid):
    // greyed out and inert. "disabled" greys out when its value is truthy;
    // "disabled_when_empty" is the declarative "disable until filled" — it
    // greys out while the referenced field is empty/blank (the common case
    // for form submit buttons, since a plain bind can't express negation).
    // "requires" gates a submit button on the PRESENCE of several fields at once
    // (the multi-field generalization of disabled_when_empty): a list of $local/
    // $state paths that must all be non-blank, else the button greys out. The
    // clean way to stop a half-filled form from submitting without hand-wiring a
    // derived "valid" flag.
    final requires = node['requires'];
    final requiresUnmet =
        requires is List &&
        requires.any(
          (b) => StateResolver.resolveString(b, state).trim().isEmpty,
        );
    final disabled =
        (node.containsKey('disabled') &&
            StateResolver.resolveGate(
              node['disabled'],
              state,
              orElse: false,
            )) ||
        // disabled_when: truthy binding disables — the same prop other
        // components already speak, so the vocabulary is uniform. It also
        // accepts one bounded comparison ("$item.stock == 0"), the row-scoped
        // case a derived_key cannot reach. orElse:false because a gate we
        // cannot parse must leave the button LIVE, never brick it.
        (node['disabled_when'] != null &&
            StateResolver.resolveGate(
              node['disabled_when'],
              state,
              orElse: false,
            )) ||
        (node['disabled_when_empty'] != null &&
            !StateResolver.resolveBool(node['disabled_when_empty'], state)) ||
        requiresUnmet;

    // Colors resolve AFTER the disabled computation so a disabled button gets
    // the dedicated neutral treatment (see Variants.disabledButtonColors)
    // instead of an opacity fade over the accent fill, which used to render
    // washed brand color with unreadable on-accent text.
    final colors = disabled
        ? Variants.disabledButtonColors(tok, variant)
        : Variants.buttonColors(
            tok,
            variant,
            ownAccent: _parseHexColor(node['accent']) != null,
          );

    final child = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (iconName != null) ...[
          Icon(_iconData(iconName), size: 18, color: colors.fg),
          SizedBox(width: tok.space('tight')),
        ],
        Flexible(
          child: _maybeEditableText(
            context,
            display: label,
            style: TextStyle(
              color: colors.fg,
              fontSize: Variants.buttonTextSize(size),
              fontWeight: FontWeight.w600,
              fontFamily: tok.bodyFamily,
            ),
            // RENDER-PLAN part 2: one line at 1x; at a large font the label
            // wraps before an ellipsis eats it. Rendered at iOS's 3.1x, one
            // line drew "Add by n…" and "Add to th…" — a button that no
            // longer says what it does. The button has no fixed height.
            maxLines: MediaQuery.textScalerOf(context).scale(1).ceil(),
            overflow: TextOverflow.ellipsis,
            expr: node['label'],
            slot: 'label',
          ),
        ),
      ],
    );

    final btn = _Pressable(
      ephemeral: ephemeral,
      pathKey: '$path#press',
      onTap:
          ((actionId == null && !hasModalTrigger) || disabled || editingLabel)
          ? null
          : () {
              void fire() {
                if (opensModal != null && opensModal.isNotEmpty) {
                  ephemeral.set('modal_open#$opensModal', true);
                }
                if (closesModal != null && closesModal.isNotEmpty) {
                  ephemeral.set('modal_open#$closesModal', false);
                }
                if (actionId != null) {
                  // Out of the field first, as a submit does on a device. A
                  // bound field adopts a new value only while nobody is in
                  // it, and a button tap never took focus – so the draft an
                  // action clears after a submit stayed in the box, one tap
                  // from sending it twice (walk, Sep 22).
                  FocusManager.instance.primaryFocus?.unfocus();
                  onAction?.call(actionId, payload);
                }
              }

              final confirm = node['confirm'];
              if (confirm != null) {
                _showConfirm(context, confirm, fire);
              } else {
                fire();
              }
            },
      builder: (pressed, hovered) {
        final bg = colors.bg;
        final overlay = pressed
            ? Colors.black.withOpacity(0.08)
            : (hovered ? Colors.black.withOpacity(0.04) : Colors.transparent);
        final container = AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          padding: Variants.buttonPadding(tok, size),
          decoration: BoxDecoration(
            color: colors.gradient == null
                ? Color.alphaBlend(overlay, bg)
                : null,
            gradient: colors.gradient,
            borderRadius: tok.brFor('control'),
            border: colors.border == null
                ? null
                : Border.all(color: colors.border!),
            boxShadow: variant == 'primary' && !pressed && !disabled
                ? tok.elevation(1)
                : const [],
          ),
          child: child,
        );
        // Dashed variant: paint the dashed outline on top (no native support).
        return colors.dashed
            ? CustomPaint(
                foregroundPainter: _DashedBorderPainter(
                  color: colors.fg.withOpacity(0.75),
                  radius: tok.radiusFor('control'),
                ),
                child: container,
              )
            : container;
      },
    );

    // No opacity fade: disabledButtonColors already renders the disabled
    // state with legible muted text on a neutral fill in both modes.
    final result = btn;

    // INSIDE A HORIZONTAL STRIP (a List laid out sideways) the strip measures
    // its cells' intrinsic widths, which a LayoutBuilder cannot answer – a row
    // of choice buttons crashed layout (MANUAL-LIFECYCLE-AUDIT F53). There is
    // no width to fill or align against in a strip anyway: natural width.
    if (_IntrinsicScope.of(context)) return result;

    if (fullWidth) {
      // full_width fills the parent ONLY when the parent gives a finite width.
      // In an unbounded-width context (e.g. a bare Flex/Row child) forcing
      // width: infinity throws "BoxConstraints forces an infinite width"; fall
      // back to natural width so a stray full_width can never crash layout.
      return LayoutBuilder(
        builder: (context, c) => c.maxWidth.isFinite
            ? SizedBox(width: double.infinity, child: result)
            : result,
      );
    }

    // DEFAULT: a button hugs its label — it must NOT inflate into a full-row bar
    // just because the content Column stretches its children to full width. We
    // align it at content width ("align": start (default) | center | end). Guard
    // rails mirror the full_width branch and the rest of the renderer:
    //   • only when width is BOUNDED — under an unbounded parent (a Flex/Row
    //     child) Align would shrink-wrap against infinite width and throw, so we
    //     return the natural button and let the row size it (unchanged behavior
    //     for buttons already living in a Flex row);
    //   • heightFactor: 1.0 shrink-wraps the vertical axis, so a stretch Column
    //     (which hands children UNBOUNDED height) can't force an infinite height.
    final align = _buttonAlign(node['align']);
    return LayoutBuilder(
      builder: (context, c) => c.maxWidth.isFinite
          // widthFactor: 1.0 shrink-wraps to the button's own width under LOOSE
          // constraints (a Wrap / control-toolbar row hands children 0..maxWidth
          // — without this the Align fills the whole line and each button drops
          // to its own row). Under the TIGHT width of a stretch content Column it
          // is forced to full width anyway, so the button still just left-aligns
          // there. heightFactor: 1.0 shrink-wraps the vertical axis so an
          // unbounded-height Column can't force an infinite height.
          ? Align(
              alignment: align,
              widthFactor: 1.0,
              heightFactor: 1.0,
              child: result,
            )
          : result,
    );
  }
  bool _looksLikeIconName(String s) => _RenderNode._iconNameRe.hasMatch(s);

  // Horizontal placement for a content-width (non-full_width) button.
  Alignment _buttonAlign(dynamic v) {
    switch (v?.toString()) {
      case 'center':
        return Alignment.center;
      case 'end':
      case 'right':
        return Alignment.centerRight;
      default:
        return Alignment.centerLeft;
    }
  }

  // Confirmation gate for destructive actions. `spec` is a message string or a
  // map {title, message, confirm_label, cancel_label, tone}. The action only
  // fires if the user confirms — the enterprise guard against instant deletes.
  void _showConfirm(
    BuildContext context,
    dynamic spec,
    VoidCallback onConfirmed,
  ) {
    final tok = t(context);
    var title = 'Are you sure?';
    var message = '';
    var confirmLabel = 'Confirm';
    var cancelLabel = 'Cancel';
    // The server sets the tone from what the action does (ConfirmToneRepair:
    // a removal is "danger", anything else the event's accent), so a tree
    // without one is not known to destroy anything – it takes the accent.
    var tone = 'accent';

    if (spec is String) {
      message = spec;
    } else if (spec is Map) {
      final rt = StateResolver.resolveString(spec['title'], state);
      if (rt.isNotEmpty) title = rt;
      message = StateResolver.resolveString(spec['message'], state);
      confirmLabel = (spec['confirm_label'] ?? 'Confirm').toString();
      cancelLabel = (spec['cancel_label'] ?? 'Cancel').toString();
      tone = (spec['tone'] ?? 'accent').toString();
    }

    showDialog<void>(
      context: context,
      useRootNavigator: _ModalScope.useRootNavigator(context),
      builder: (ctx) => AlertDialog(
        backgroundColor: tok.surface,
        surfaceTintColor: Colors.transparent,
        title: Text(title, style: tok.headingStyle('h3')),
        content: message.isEmpty
            ? null
            : Text(message, style: tok.bodyStyle('md')),
        actions: [
          TextButton(
            style: eventPanelLinkStyle(tok),
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(cancelLabel),
          ),
          FilledButton(
            // A removal is the house's one red; the event's main action is
            // its accent; any other tone keeps its colour and measured ink.
            style: tone == 'danger'
                ? eventPanelDangerStyle()
                : (tone == 'accent' || tone == 'primary')
                    ? eventPanelPrimaryStyle(tok)
                    : eventPanelPrimaryStyle(tok).copyWith(
                        backgroundColor: WidgetStatePropertyAll(tok.toneColor(tone)),
                        foregroundColor: WidgetStatePropertyAll(tok.onTone(tone)),
                      ),
            onPressed: () {
              Navigator.of(ctx).pop();
              onConfirmed();
            },
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
  }

  Widget _link(BuildContext context) {
    final tok = t(context);
    final label = StateResolver.resolveString(node['label'], state);
    final actionId = node['action_id'] as String?;
    final editingLabel =
        EditScope.of(context) &&
        _hostViewer(state) &&
        _stateOwnerKey(node['label']) != null;
    return _Pressable(
      ephemeral: ephemeral,
      pathKey: '$path#link',
      onTap: actionId == null || editingLabel
          ? null
          : () => onAction?.call(actionId, null),
      builder: (pressed, hovered) => _maybeEditableText(
        context,
        display: label,
        style: tok
            .bodyStyle('md', color: tok.accentInk)
            .copyWith(
              // A pale accent falls back to text colour (accentInk), and a
              // link in text colour is only a link if it is underlined.
              decoration: hovered || !tok.accentReads
                  ? TextDecoration.underline
                  : TextDecoration.none,
              decorationColor: tok.accentInk,
            ),
        expr: node['label'],
        slot: 'label',
      ),
    );
  }

  /// Accordion: dual-mode per the architecture.
  /// - If `bind` ($local path) is provided, open/closed is OBSERVABLE state and
  ///   toggling dispatches `toggle_action` (synced/meaningful path).
  /// - If no `bind`, open/closed is EPHEMERAL: stored in the ephemeral bag keyed
  ///   by node path, unaddressable by the AST. Pure visual polish.
  Widget _accordion(BuildContext context) {
    final tok = t(context);
    final title = StateResolver.resolveString(node['title'], state);
    final bind = node['bind'] as String?;
    final toggleAction = node['toggle_action'] as String?;

    final bool open;
    final VoidCallback onToggle;
    // For an UNBOUND accordion (renderer-owned ephemeral open state), a real
    // descendant action collapses it — so a tap-to-reveal add form closes
    // itself on submit. Left null for bound accordions (their open state is
    // app-owned via toggle_action) and when "collapse_on_action" is false.
    void Function(String, dynamic)? childActionOverride;
    if (bind != null) {
      open = StateResolver.resolveBool(bind, state);
      onToggle = () {
        if (toggleAction != null) onAction?.call(toggleAction, null);
      };
    } else {
      final key = '$path#open';
      open = ephemeral.get<bool>(key, node['default_open'] == true);
      onToggle = () =>
          ephemeral.toggle(key, fallback: node['default_open'] == true);
      if (node['collapse_on_action'] != false) {
        childActionOverride = (id, payload) {
          // Ignore internal traffic (typing = __input_update__, owner edits =
          // __owner_*) so the panel stays open while it's being filled in;
          // collapse only on a genuine app action (the form's submit).
          if (!id.startsWith('__')) ephemeral.set(key, false);
          onAction?.call(id, payload);
        };
      }
    }

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: tok.border),
        borderRadius: tok.brFor('card'),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            borderRadius: tok.brFor('card'),
            onTap: onToggle,
            child: Padding(
              padding: tok.pad('snug'),
              child: _safeRow([
                Expanded(
                  child: _maybeEditableText(
                    context,
                    display: title,
                    style: tok.bodyStyle('md', weight: 'semibold'),
                    expr: node['title'],
                    slot: 'title',
                  ),
                ),
                AnimatedRotation(
                  turns: open ? 0.5 : 0,
                  duration: const Duration(milliseconds: 150),
                  child: Icon(Icons.keyboard_arrow_down, color: tok.textMuted),
                ),
              ]),
            ),
          ),
          AnimatedCrossFade(
            firstChild: const SizedBox(width: double.infinity),
            // To the left edge: the open answer, as wide as its own words, sat
            // centred under a left-aligned question (walk, Journey 35: the FAQ).
            secondChild: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  tok.space('snug'),
                  0,
                  tok.space('snug'),
                  tok.space('snug'),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: _children(context,
                      onActionOverride: childActionOverride),
                ),
              ),
            ),
            crossFadeState: open
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            duration: const Duration(milliseconds: 180),
          ),
        ],
      ),
    );
  }

  // ==========================================================================
  // INPUTS
  // ==========================================================================

  Widget _textInput(
    BuildContext context, {
    bool isSearch = false,
    bool isNumber = false,
    bool isArea = false,
  }) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    var value = StateResolver.resolveBindString(bind, state);

    // A NUMBER input seeded to numeric 0 (or null) should show its placeholder,
    // not a literal "0" that hides the hint ("Price", "How many?"). A user-typed
    // "0" arrives as a String and is preserved, so real entries still display.
    if (isNumber) {
      final raw = StateResolver.resolveBind(bind, state);
      if (raw == null || raw == 0 || raw == 0.0) value = '';
    }

    return _BoundTextField(
      // The synced value is the source of truth. When an action clears the
      // bound key (e.g. publish sets it to ""), this value changes and the
      // field reconciles — fixing the legacy "doesn't reset on publish" bug.
      syncedValue: value,
      decoration: Variants.inputDecoration(
        tok,
        // Search fields default to the soft FILLED style (rounded, inset
        // surface, magnifier) — the modern search-bar look — while regular
        // inputs keep the outline default. An explicit variant still wins.
        variant: node['variant'] as String? ?? (isSearch ? 'filled' : 'outline'),
        size: node['size'] as String?,
        placeholder: StateResolver.resolveString(node['placeholder'], state),
        helperText: StateResolver.resolveString(node['helper'], state).isEmpty
            ? null
            : StateResolver.resolveString(node['helper'], state),
        // Inline validation, two layers (both optional):
        //  1. Explicit BYO: bind `error` to a $local/derived message — when
        //     non-empty the field shows it (unchanged legacy behavior).
        //  2. DECLARATIVE rules (required / min_length / max_length / min / max /
        //     pattern / email): the renderer computes the error itself, shown
        //     once the field is touched (for `required`) or as soon as the
        //     content is invalid. No hand-wired conditionals, no bad submits.
        errorText: () {
          final e = StateResolver.resolveString(node['error'], state);
          if (e.isNotEmpty) return e;
          // EMPTIED BY AN ACTION, NOT BY THE PERSON (walk, Oct 1 2026): a
          // claim card's button clears its drafts (clear_bind) after a
          // successful add, and the field still counted as touched, so the
          // first thing a guest saw after "I'm bringing this" was a red
          // "Required". Touched only counts while the field is empty because
          // they emptied it themselves.
          final typed = ephemeral.get<String>('$path#typed', '');
          final touched = ephemeral.get<bool>('$path#touched', false) &&
              !(value.trim().isEmpty && typed.trim().isNotEmpty);
          return _declaredFieldError(value, touched);
        }(),
        prefixIcon: isSearch
            ? Icon(Icons.search, size: 18, color: tok.textMuted)
            : null,
      ),
      keyboardType: isNumber
          ? const TextInputType.numberWithOptions(decimal: true)
          : (isArea ? TextInputType.multiline : TextInputType.text),
      minLines: isArea ? (_optInt(node['rows']) ?? 4) : 1,
      maxLines: isArea ? (_optInt(node['rows']) ?? 4) : 1,
      style: tok.bodyStyle('md'),
      onChanged: (v) {
        // Mark touched on first edit so a `required` error only appears after
        // the user has interacted (ephemeral, per-client — never synced).
        if (ephemeral.get<bool>('$path#touched', false) != true) {
          ephemeral.set('$path#touched', true);
        }
        ephemeral.setQuiet('$path#typed', v);
        // write_action: the GUARDED write channel — honored for EVERY input,
        // text inputs included (the component_reference contract says
        // "write_action (every input)"). An input bound to shared $state fires
        // the named action with {value} so the executor enforces
        // owner_only/host_only, instead of the open __input_update__ path.
        // That open path also stores under the LITERAL bind key server-side
        // (Map.put(base, bind, value)), so a "$state.foo" bind lands under a junk
        // "$state.foo" key while the display reads "foo" — the value silently
        // vanishes on the next rebuild. Routing through write_action fixes both:
        // the write is gated AND lands on the real key. The open write is
        // suppressed; the field re-renders from server-confirmed state.
        final writeAction = node['write_action'] as String?;
        if (writeAction != null && writeAction.isNotEmpty) {
          onAction?.call(writeAction, {'value': v});
          return;
        }
        onAction?.call('__input_update__', {'bind': normalized, 'value': v});
      },
    );
  }

  // Compute a declarative validation error for a text/number input from the
  // rules on the node, or null when valid. `error_message` overrides the default
  // per-rule copy. `required` only fires once the field is touched; every other
  // rule fires as soon as there's (invalid) content, so a partial entry is
  // flagged without nagging an untouched blank. Pure over the bound value — no
  // extra state, so validity can't drift out of sync.
  String? _declaredFieldError(String value, bool touched) {
    final v = value.trim();
    final custom = StateResolver.resolveString(node['error_message'], state);
    String msg(String d) => custom.isNotEmpty ? custom : d;

    if (v.isEmpty) {
      if (node['required'] == true && touched) return msg('Required');
      return null;
    }
    final minLen = _optInt(node['min_length']);
    if (minLen != null && v.length < minLen) {
      return msg('Must be at least $minLen characters');
    }
    final maxLen = _optInt(node['max_length']);
    if (maxLen != null && v.length > maxLen) {
      return msg('Must be at most $maxLen characters');
    }
    if (node['email'] == true &&
        !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(v)) {
      return msg('Enter a valid email');
    }
    final pattern = node['pattern'];
    if (pattern is String && pattern.isNotEmpty) {
      try {
        if (!RegExp(pattern).hasMatch(v)) return msg('Invalid format');
      } catch (_) {
        // A malformed pattern must never crash the field — skip it.
      }
    }
    final minN = _optDouble(node['min']);
    final maxN = _optDouble(node['max']);
    if (minN != null || maxN != null) {
      final n = double.tryParse(v);
      if (n != null) {
        if (minN != null && n < minN) return msg('Must be $minN or more');
        if (maxN != null && n > maxN) return msg('Must be $maxN or less');
      }
    }
    return null;
  }

  // BARCODE / QR SCANNER — opens the camera, reads a code, writes it to "bind"
  // and fires "action_id" (e.g. look the code up). Scans once then stops (a
  // fresh mount re-arms). For inventory, check-in, ticketing, price lookups.
  Widget _barcodeScanner(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String?;
    final normalized = bind != null ? StateResolver.normalizeBind(bind) : null;
    final actionId = node['action_id'] as String?;
    final height = _optDouble(node['height']) ?? 280;
    return _ScannerView(
      tok: tok,
      height: height,
      onScan: (code) {
        if (normalized != null) {
          onAction?.call('__input_update__', {
            'bind': normalized,
            'value': code,
          });
        }
        if (actionId != null && actionId.isNotEmpty) {
          onAction?.call(actionId, code);
        }
      },
    );
  }

  // MEMBERPICKER — assign a thing to a REAL signed-in member (carpool driver,
  // chore owner, task assignee) instead of a hand-rolled roster that drifts from
  // the app's actual membership. Surfaces the live members, stores the chosen
  // member's ID in "bind", and shows their NAME (no id→name denormalization to
  // hand-wire). Fires "action_id" on pick.
  //   {"type":"MemberPicker","bind":"$local.assignee","placeholder":"Assign to…"}
  // ==========================================================================
  // PLACE INPUT — type a place or address, pick from live suggestions.
  //
  // The one control that turns a typed string into a REAL place: name, address,
  // and coordinates. Anything the AST could hand-build here (a TextInput plus a
  // Button) produces a string the platform can never resolve to a location, so
  // this is a primitive rather than an idiom.
  //
  // Suggestions come from the host via [onPlaceSearch] -> a synchronous channel
  // lookup. Deliberately NOT a fetch_data action: that would write shared state
  // and broadcast to every viewer on each keystroke, and non-owners would trip
  // the dispatch spam guard partway through a word.
  //
  // On pick, the whole place map goes to the bind and the node's action_id
  // fires with it (via _emitInput), so an app appends the row with a plain
  // array_push over $local — no new action type needed. "value_field" narrows
  // the write to a single key ("formatted", "name") for apps that only want the
  // text.
  // ==========================================================================
  Widget _placeInput(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = bind.isNotEmpty ? StateResolver.normalizeBind(bind) : null;
    final placeholder = StateResolver.resolveString(node['placeholder'], state);
    final valueField = node['value_field'] as String?;
    final actionId = node['action_id'] as String?;

    // No host lookup (preview and export surfaces render without channel
    // callbacks): degrade to a plain text field instead of a dead control. The
    // user can still type a name; they just get no suggestions.
    if (onPlaceSearch == null) return _textInput(context);

    // The bind may hold a full place map (the default) or a plain string (when
    // value_field narrowed it). Show whichever reads as the current selection.
    final raw = bind.isNotEmpty ? StateResolver.resolve(bind, state) : null;
    final current = raw is Map
        ? (raw['name'] ?? raw['formatted'] ?? '').toString()
        : (raw?.toString() ?? '');

    return _PlaceInputField(
      tok: tok,
      ephemeral: ephemeral,
      pathKey: path,
      current: current,
      placeholder: placeholder.isEmpty ? 'Search a place or address…' : placeholder,
      search: onPlaceSearch!,
      onPick: (place) {
        final value = valueField != null ? place[valueField] : place;
        if (normalized != null) {
          _emitInput(normalized, value);
        } else if (actionId != null && actionId.isNotEmpty) {
          onAction?.call(actionId, value);
        }
      },
    );
  }

  Widget _memberPicker(BuildContext context) {
    final tok = t(context);
    if (onListMembers == null) return const SizedBox.shrink();
    final bind = node['bind'] as String?;
    final normalized = bind != null ? StateResolver.normalizeBind(bind) : null;
    final selectedId = bind != null
        ? StateResolver.resolveString(bind, state)
        : '';
    final placeholder = StateResolver.resolveString(node['placeholder'], state);
    final actionId = node['action_id'] as String?;
    return _MemberPickerField(
      tok: tok,
      loadMembers: onListMembers!,
      selectedId: selectedId,
      placeholder: placeholder.isEmpty ? 'Select a person…' : placeholder,
      onPick: (id) {
        // _emitInput writes $local/$state AND fires the node's own action_id, so
        // when there's a bind that's all we need; action-only pickers still fire.
        if (normalized != null) {
          _emitInput(normalized, id);
        } else if (actionId != null && actionId.isNotEmpty) {
          onAction?.call(actionId, id);
        }
      },
    );
  }

  // SIGNATURE PAD — draw a signature; Save exports it as a PNG data-URL written
  // to "bind" (store it on a record for proof). For waivers, deliveries, consent.
  Widget _signaturePad(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final height = _optDouble(node['height']) ?? 200;
    return _SignatureView(
      tok: tok,
      height: height,
      onSaved: (dataUrl) => onAction?.call('__input_update__', {
        'bind': normalized,
        'value': dataUrl,
      }),
    );
  }

  // After an input writes its bound $local value, optionally fire a follow-on
  // action (node['action_id']) so a control can DRIVE logic — e.g. a city
  // dropdown that refetches news on change. The bind write happens first, so the
  // action sees the updated $local. Pass the new value as the action payload.
  void _emitInput(String normalizedBind, dynamic value) {
    // write_action: the GUARDED write channel for an input bound to shared
    // state. Instead of the open __input_update__ path (which any member can
    // write through), the input fires the named action with {"value": ...} —
    // the EditInline payload convention — so the executor enforces
    // owner_only/host_only like any other action. The open write is
    // suppressed entirely: the control re-renders from the server-confirmed
    // state, never from an ungated local echo.
    final writeAction = node['write_action'] as String?;
    if (writeAction != null && writeAction.isNotEmpty) {
      onAction?.call(writeAction, {'value': value});
      return;
    }
    onAction?.call('__input_update__', {
      'bind': normalizedBind,
      'value': value,
    });
    final actionId = node['action_id'] as String?;
    if (actionId != null && actionId.isNotEmpty) {
      onAction?.call(
        actionId,
        StateResolver.resolve(node['action_payload'], state) ?? value,
      );
    }
  }

  // ==========================================================================
  // FILE INPUT — in-app upload. The host screen owns pick/presign/upload via
  // [onPickFile]; this widget only shows state and writes the hosted URL to
  // the bound $local key (then fires action_id like any other input, so apps
  // can collection_insert the URL).
  // ==========================================================================
  Widget _fileInput(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final current = StateResolver.resolveBindString(bind, state);
    final accept = node['accept'] as String? ?? 'any';
    final label = StateResolver.resolveString(node['label'], state);
    final uploadingKey = '$path#uploading';
    final uploading = ephemeral.get(uploadingKey, false);
    final hasFile = current.isNotEmpty;

    // "import_to":"<collection>" turns this into a runtime bulk IMPORT: after the
    // CSV uploads, its rows are appended into that collection (owner-only,
    // server-side). "import_mode":"replace" wipes the collection first.
    final importTo = node['import_to'] as String?;

    Future<void> pick() async {
      if (onPickFile == null) return;
      ephemeral.set(uploadingKey, true);
      try {
        final url = await onPickFile!(accept);
        if (url != null && url.isNotEmpty) {
          if (importTo != null && importTo.isNotEmpty && onImportCsv != null) {
            final mode = (node['import_mode'] as String?) ?? 'append';
            // Server appends/replaces rows and broadcasts the refreshed
            // collection, so the imported rows appear for everyone.
            await onImportCsv!(importTo, url, mode);
            _emitInput(normalized, url);
          } else {
            _emitInput(normalized, url);
          }
        }
      } finally {
        ephemeral.set(uploadingKey, false);
      }
    }

    // No upload hook means no account behind this viewer (the guest screen
    // passes none). Offer the door instead of disabling the button.
    if (onPickFile == null && onAction != null) {
      final what = accept == 'image' ? 'a photo' : 'a file';
      return OutlinedButton.icon(
        onPressed: () => onAction!(kSignInAction, {'reason': 'upload'}),
        icon: const Icon(Icons.lock_open_outlined, size: 16),
        label: Text(label.isNotEmpty ? label : 'Sign in to add ' + what),
      );
    }

    final button = OutlinedButton.icon(
      onPressed: (uploading || onPickFile == null) ? null : pick,
      icon: uploading
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(
              hasFile ? Icons.check_circle : Icons.upload_file,
              size: 18,
              color: hasFile ? tok.toneInk('success') : null,
            ),
      label: Text(
        uploading
            ? 'Uploading…'
            : hasFile
            ? (label.isEmpty ? 'Replace file' : '$label ✓')
            : (label.isEmpty ? 'Upload file' : label),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );

    // For image attachments, show a thumbnail of what was uploaded — the
    // attachment reads as "attached", not just a checkmark.
    final isImage = accept == 'image' || accept.contains('image');
    if (hasFile && isImage) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: tok.brFor('card'),
            child: Image.network(
              current,
              height: 140,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Container(
                height: 140,
                width: 200,
                color: tok.surfaceInset,
                alignment: Alignment.center,
                child: Icon(Icons.broken_image_outlined, color: tok.textFaint),
              ),
            ),
          ),
          SizedBox(height: tok.space('tight')),
          button,
        ],
      );
    }

    return button;
  }

  // ==========================================================================
  // IMAGE VIEWER — zoomable/pannable image (dependency-free InteractiveViewer).
  // ==========================================================================
  Widget _imageViewer(BuildContext context) {
    final tok = t(context);
    final src = StateResolver.resolveString(node['src'], state);
    final height = _optDouble(node['height']) ?? 320;

    if (src.isEmpty) return const SizedBox.shrink();

    return ClipRRect(
      borderRadius: tok.brFor('card'),
      child: Container(
        height: height,
        color: tok.surfaceInset,
        child: InteractiveViewer(
          maxScale: 6,
          child: Center(
            child: Image.network(
              src,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) =>
                  Icon(Icons.broken_image, size: 40, color: tok.textFaint),
            ),
          ),
        ),
      ),
    );
  }

  // ==========================================================================
  // PDF VIEWER — inline on web (browser-native iframe rendering); document
  // card with a copy-link fallback elsewhere. Never pretends to render pages
  // on platforms where it can't.
  // ==========================================================================
  Widget _pdfViewer(BuildContext context) {
    final tok = t(context);
    final src = StateResolver.resolveString(node['src'], state);
    final height = _optDouble(node['height']) ?? 480;
    final title = StateResolver.resolveString(node['title'], state);

    if (src.isEmpty) return const SizedBox.shrink();

    if (pdf_view.pdfInlineSupported) {
      return ClipRRect(
        borderRadius: tok.brFor('card'),
        child: Container(
          decoration: BoxDecoration(border: Border.all(color: tok.border)),
          child: pdf_view.buildPdfView(src, height),
        ),
      );
    }

    // Fallback (mobile/desktop): document card + copy link.
    final segments = Uri.tryParse(src)?.pathSegments ?? const <String>[];
    final name = title.isNotEmpty
        ? title
        : (segments.isNotEmpty ? segments.last : 'Document');

    return Container(
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.border),
      ),
      child: _safeRow([
        Icon(Icons.picture_as_pdf, size: 32, color: tok.toneInk('danger')),
        SizedBox(width: tok.space('snug')),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name,
                style: tok.bodyStyle('md', weight: 'semibold'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                'PDF document',
                style: tok.bodyStyle('sm', color: tok.textMuted),
              ),
            ],
          ),
        ),
        TextButton.icon(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: src));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBarCapped(
                const SnackBar(content: Text('Document link copied')),
              );
            }
          },
          icon: const Icon(Icons.link, size: 16),
          label: const Text('Copy link'),
        ),
      ]),
    );
  }

  // Shared option resolution for choice controls (Select / SegmentedControl).
  // Builds {value,label} entries from a live `options_source` (mapped through
  // option_value/option_label) or a static `options` list, then optionally
  // prepends a synthetic "all" entry so a DATA-SOURCED filter can still offer
  // the unfiltered view — closing the gap where live labels (options_source)
  // and a static "All" choice were mutually exclusive. One place, so both
  // controls behave identically: declarative data in, no logic in the tree.
  /// Options for THIS node. Kept as a thin wrapper so Form/CollectionForm/
  /// FormCard fields — which are plain maps, not nodes — resolve their choices
  /// through exactly the same rules as a standalone Select.
  List<Map> _resolveOptions() => _optionsFor(node);

  List<Map> _optionsFor(Map node) {
    List<Map> options;
    if (node['options_source'] != null) {
      final vKey = (node['option_value'] ?? 'value').toString();
      final lKey = (node['option_label'] ?? 'label').toString();
      options = [
        for (final row in StateResolver.resolveList(
          node['options_source'],
          state,
        ))
          if (row is Map)
            {
              'value': (row[vKey] ?? row['id'] ?? '').toString(),
              'label':
                  (row[lKey] ?? row['name'] ?? row[vKey] ?? row['id'] ?? '')
                      .toString(),
            }
          // Scalar option: a $state array of plain strings/numbers. Use the value
          // for both value+label. This lets ONE editable $state string array feed
          // both a ChipGroup (curated in Edit Mode) AND a Select/RadioGroup/
          // SegmentedControl (pick), instead of a parallel hardcoded `options`
          // list that drifts out of sync.
          else if (row != null && row is! List)
            {'value': row.toString(), 'label': row.toString()},
      ];
    } else {
      // Static options. Accept the aliases the model actually emits
      // ('choices'/'items') and SCALAR entries (plain strings/numbers →
      // value=label) — the options_source path always accepted scalars, but
      // this path silently discarded them (whereType<Map>), which rendered a
      // dropdown with a chevron and ZERO choices: a dead end the user could
      // never complete ("options":["Long","Short"] → empty Select).
      final raw =
          (node['options'] ?? node['choices'] ?? node['items']) as List? ??
          const [];
      options = [
        for (final o in raw)
          if (o is Map)
            o
          else if (o != null && o is! List)
            {'value': o.toString(), 'label': o.toString()},
      ];
    }

    final allOpt = node['all_option'];
    if (allOpt != null && allOpt != false) {
      final label = (allOpt is String && allOpt.trim().isNotEmpty)
          ? allOpt
          : 'All';
      final hasAll = options.any((o) => o['value']?.toString() == 'all');
      if (!hasAll) {
        options = [
          {'value': 'all', 'label': label},
          ...options,
        ];
      }
    }
    return options;
  }

  Widget _select(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final current = StateResolver.resolveBindString(bind, state);
    // Options can be static ("options") or data-bound from a $state list
    // ("options_source", e.g. a collection). For a data-bound source, each
    // record is mapped through option_value/option_label keys (defaulting to
    // value/id and label/name) into the {value,label} shape used below.
    final options = _resolveOptions();

    // NEVER-DEAD FALLBACK: a Select with no choices at all (no options after
    // alias/scalar normalization AND no options_source — a generation bug the
    // validators now reject, but shipped apps predate them) degrades to a
    // free-text field on the SAME bind. The user can still complete and
    // submit the form; an empty dropdown is a dead end. An options_source
    // that resolves empty keeps the dropdown (its data can arrive later).
    if (options.isEmpty && node['options_source'] == null) {
      return _textInput(context);
    }

    // INSIDE A MODAL: no pushed routes. A hoisted Modal lives in a manually
    // inserted OverlayEntry, which sits ABOVE every Navigator route entry — so
    // DropdownButton's menu (a pushed _DropdownRoute) opens BEHIND the card and
    // its scrim. The control looks alive, the list is simply invisible under the
    // dim layer. `_form` already solved this for its select-type FIELDS; a bare
    // <Select> dropped straight into a Modal — the shape the generator most
    // often emits for "pick a person, pick a thing, submit" — never got the same
    // treatment and reproduced the bug exactly.
    //
    // Same remedy, same ephemeral open-key convention: an inline disclosure that
    // expands in place inside the modal's own scroll view. No route, no overlay,
    // nothing to stack wrongly.
    if (context.getElementForInheritedWidgetOfExactType<_ModalScope>() != null) {
      return _inlineSelect(context, options, normalized, current);
    }

    // DropdownButton(isExpanded: true) uses an internal Expanded, which requires
    // a *bounded* width. If a Select is dropped into a row as a plain child, the
    // row measures it with unbounded width and that Expanded asserts ("non-zero
    // flex but incoming width constraints are unbounded"). Guard it: only expand
    // when the incoming width is finite; otherwise let the dropdown size to its
    // content so it can never crash regardless of how it's placed.
    return LayoutBuilder(
      builder: (context, constraints) {
        final bounded = constraints.maxWidth.isFinite;
        return Container(
          padding: EdgeInsets.symmetric(horizontal: tok.space('snug')),
          decoration: BoxDecoration(
            color: (node['variant'] == 'filled') ? tok.surfaceInset : null,
            border: Border.all(color: tok.border),
            borderRadius: tok.brFor('control'),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              isExpanded: bounded,
              value: options.any((o) => o['value']?.toString() == current)
                  ? current
                  : null,
              hint: Text(
                StateResolver.resolveString(node['placeholder'], state),
                style: tok.bodyStyle('md', color: tok.textFaint),
              ),
              dropdownColor: tok.surface,
              style: tok.bodyStyle('md'),
              icon: Icon(Icons.expand_more, color: tok.textMuted),
              items: [
                for (final o in options)
                  DropdownMenuItem(
                    value: o['value']?.toString(),
                    child: Text(StateResolver.resolveString(o['label'], state)),
                  ),
              ],
              onChanged: (v) => _emitInput(normalized, v),
            ),
          ),
        );
      },
    );
  }

  /// Route-free <Select> for use inside a Modal — see the guard in [_select].
  /// Mirrors the inline picker `_form` renders for its select-type fields, so
  /// the two look and behave identically wherever a modal form is assembled.
  /// Open state is renderer-ephemeral and keyed by this node's path, so two
  /// Selects in one modal open independently and neither is ever synced.
  Widget _inlineSelect(
    BuildContext context,
    List<Map> options,
    String normalized,
    String current,
  ) {
    final tok = t(context);
    final openKey = '$path#selopen';
    final isOpen = ephemeral.get<bool>(openKey, false);
    final placeholder = StateResolver.resolveString(node['placeholder'], state);

    Map? selected;
    for (final o in options) {
      if (o['value']?.toString() == current) {
        selected = o;
        break;
      }
    }

    final selLabel = selected != null
        ? StateResolver.resolveString(
            selected['label'] ?? selected['value'],
            state,
          )
        : (placeholder.isEmpty ? 'Select…' : placeholder);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          onTap: () => ephemeral.set(openKey, !isOpen),
          borderRadius: tok.brFor('control'),
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: tok.space('snug'),
              vertical: tok.space('snug'),
            ),
            decoration: BoxDecoration(
              color: (node['variant'] == 'filled') ? tok.surfaceInset : null,
              border: Border.all(color: tok.border),
              borderRadius: tok.brFor('control'),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    selLabel,
                    style: tok.bodyStyle(
                      'md',
                      color: selected != null ? tok.textStrong : tok.textFaint,
                    ),
                  ),
                ),
                Icon(
                  isOpen ? Icons.expand_less : Icons.expand_more,
                  size: 20,
                  color: tok.textMuted,
                ),
              ],
            ),
          ),
        ),
        if (isOpen) ...[
          SizedBox(height: tok.space('xtight')),
          Container(
            decoration: BoxDecoration(
              border: Border.all(color: tok.border),
              borderRadius: tok.brFor('control'),
              color: tok.surface,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final o in options)
                  InkWell(
                    onTap: () {
                      _emitInput(normalized, o['value']?.toString());
                      ephemeral.set(openKey, false);
                    },
                    child: Container(
                      width: double.infinity,
                      padding: EdgeInsets.symmetric(
                        horizontal: tok.space('snug'),
                        vertical: tok.space('snug'),
                      ),
                      child: Text(
                        StateResolver.resolveString(o['label'] ?? o['value'], state),
                        style: tok.bodyStyle(
                          'md',
                          color: (o['value']?.toString() == current)
                              ? tok.toneInk('accent')
                              : tok.textStrong,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _toggle(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final on = StateResolver.resolveBool(bind, state);
    final tone = node['tone'] as String? ?? 'accent';
    return _safeRow([
      // The platform's one yes/no switch, in this event's colours – the same
      // switch the host tools draw beside the page.
      MimiToggle(
        value: on,
        tokens: tok,
        tone: tone,
        onChanged: (v) => _emitInput(normalized, v),
      ),
      if (node['label'] != null) ...[
        SizedBox(width: tok.space('tight')),
        Expanded(
          child: _maybeEditableText(
            context,
            display: StateResolver.resolveString(node['label'], state),
            style: tok.bodyStyle('md'),
            expr: node['label'],
            slot: 'label',
          ),
        ),
      ],
    ]);
  }

  Widget _checkbox(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final on = StateResolver.resolveBool(bind, state);
    final tone = node['tone'] as String? ?? 'accent';
    // The platform's one checkbox look (mimiCheckboxTheme), in this event's
    // colours and the node's tone.
    final look = mimiCheckboxTheme(tokens: tok, tone: tone);
    return _safeRow(crossAxisAlignment: CrossAxisAlignment.center, [
      Checkbox(
        value: on,
        fillColor: look.fillColor,
        checkColor: look.checkColor?.resolve(const {}),
        side: look.side,
        onChanged: (v) => _emitInput(normalized, v ?? false),
      ),
      if (node['label'] != null)
        Expanded(
          child: _maybeEditableText(
            context,
            display: StateResolver.resolveString(node['label'], state),
            style: tok.bodyStyle('md'),
            expr: node['label'],
            slot: 'label',
          ),
        ),
    ]);
  }

  // RadioGroup: mutually-exclusive options bound to one $local key. Same
  // read/write idiom as _select (options list of {value,label}, __input_update__
  // on change) but rendered as a vertical list of radio rows. Options resolve
  // through the SHARED _resolveOptions like every other pick control — static
  // "options" OR a live "options_source" ($state list of strings or maps).
  // RadioGroup was the one pick control that read node['options'] directly,
  // so a data-bound quiz ("options_source":"$state.current_question.options")
  // rendered ZERO choices: the question showed, the submit button waited on a
  // $local choice that could never be made, and the app looked answer-less.
  Widget _radioGroup(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final current = StateResolver.resolveBindString(bind, state);
    final options = _resolveOptions();
    final tone = node['tone'] as String? ?? 'accent';
    final gap = tok.space('tight');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (node['label'] != null) ...[
          _maybeEditableText(
            context,
            display: StateResolver.resolveString(node['label'], state),
            style: tok.bodyStyle('sm', color: tok.textMuted),
            expr: node['label'],
            slot: 'label',
          ),
          SizedBox(height: gap),
        ],
        for (final o in options)
          InkWell(
            onTap: () => _emitInput(normalized, o['value']?.toString()),
            borderRadius: tok.brFor('control'),
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: gap * 0.5),
              child: _safeRow([
                Radio<String>(
                  value: o['value']?.toString() ?? '',
                  groupValue: current,
                  fillColor: mimiRadioTheme(tokens: tok, tone: tone).fillColor,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onChanged: (v) => _emitInput(normalized, v),
                ),
                SizedBox(width: tok.space('tight')),
                Expanded(
                  child: Text(
                    StateResolver.resolveString(o['label'], state),
                    style: tok.bodyStyle('md'),
                  ),
                ),
              ]),
            ),
          ),
      ],
    );
  }

  // MultiSelect: pick SEVERAL options (tags, assignees, categories). Bound to a
  // $local LIST. Options are static ("options") or data-bound ("options_source"
  // + option_value/option_label), like Select. Tapping a chip toggles its value
  // in the bound list.
  Widget _multiSelect(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final tone = node['tone'] as String? ?? 'accent';
    final current = StateResolver.resolveList(
      bind,
      state,
    ).map((e) => e.toString()).toSet();

    List<Map> options;
    if (node['options_source'] != null) {
      final vKey = (node['option_value'] ?? 'value').toString();
      final lKey = (node['option_label'] ?? 'label').toString();
      options = [
        for (final row in StateResolver.resolveList(
          node['options_source'],
          state,
        ))
          if (row is Map)
            {
              'value': (row[vKey] ?? row['id'] ?? '').toString(),
              'label':
                  (row[lKey] ?? row['name'] ?? row[vKey] ?? row['id'] ?? '')
                      .toString(),
            }
          // Scalar option: a $state array of plain strings/numbers. Use the value
          // for both value+label. This lets ONE editable $state string array feed
          // both a ChipGroup (curated in Edit Mode) AND a Select/RadioGroup/
          // SegmentedControl (pick), instead of a parallel hardcoded `options`
          // list that drifts out of sync.
          else if (row != null && row is! List)
            {'value': row.toString(), 'label': row.toString()},
      ];
    } else {
      options = (node['options'] as List?)?.whereType<Map>().toList() ?? [];
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (node['label'] != null) ...[
          Text(
            StateResolver.resolveString(node['label'], state),
            style: tok.bodyStyle('sm', color: tok.textMuted),
          ),
          SizedBox(height: tok.space('tight')),
        ],
        Wrap(
          spacing: tok.space('xtight'),
          runSpacing: tok.space('xtight'),
          children: [
            for (final o in options)
              Builder(
                builder: (_) {
                  final val = o['value']?.toString() ?? '';
                  final selected = current.contains(val);
                  return _Pressable(
                    ephemeral: ephemeral,
                    pathKey: '$path#ms/$val',
                    onTap: () {
                      final next = Set<String>.from(current);
                      selected ? next.remove(val) : next.add(val);
                      _emitInput(normalized, next.toList());
                    },
                    builder: (pressed, hovered) => AnimatedContainer(
                      duration: const Duration(milliseconds: 90),
                      padding: tok.padSymmetric(h: 'snug', v: 'tight'),
                      decoration: BoxDecoration(
                        color: selected
                            ? tok.toneColor(tone)
                            : tok.surfaceInset,
                        borderRadius: tok.brFor('control'),
                        border: Border.all(
                          color: selected ? tok.toneColor(tone) : tok.border,
                        ),
                      ),
                      // A CHIP IS AS WIDE AS ITS WORDS (walk, Oct 1 2026):
                      // _safeRow takes the full width whenever its width is
                      // bounded, and inside this Wrap it always is – so every
                      // option drew as a full-width bar, one per line.
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (selected) ...[
                            Icon(Icons.check, size: 14, color: tok.onAccent),
                            SizedBox(width: tok.space('xtight')),
                          ],
                          Flexible(
                            child: Text(
                              StateResolver.resolveString(o['label'], state),
                              style: tok.bodyStyle(
                                'sm',
                                weight: selected ? 'semibold' : 'normal',
                                color: selected ? tok.onAccent : tok.textStrong,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ],
    );
  }

  // Stepper: a number bound to $local with −/+ buttons. Reads like _slider
  // (numeric bind, min/max/step), writes the new clamped value via
  // __input_update__. step defaults to 1.
  Widget _stepper(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final raw = StateResolver.resolveBind(bind, state);
    final min = _optDouble(node['min']);
    final max = _optDouble(node['max']);
    final step = _optDouble(node['step']) ?? 1;
    final current = (raw is num ? raw.toDouble() : (min ?? 0)).toDouble();
    final tone = node['tone'] as String? ?? 'accent';

    void emit(double next) {
      var v = next;
      if (min != null && v < min) v = min;
      if (max != null && v > max) v = max;
      // Emit an int when the value is whole, so $local stays clean (e.g. 3 not 3.0).
      final out = v == v.roundToDouble() ? v.toInt() : v;
      // _emitInput, not a raw __input_update__: it honors write_action, which
      // the registry advertises on this component and the doctrine tells authors
      // to use for any shared-config knob. Emitting the open write directly sent
      // a "$state.x" bind down a path that stores it under that LITERAL key, so
      // the display (reading "x") never changed and the +/- looked dead.
      _emitInput(normalized, out);
    }

    final atMin = min != null && current <= min;
    final atMax = max != null && current >= max;
    final display = current == current.roundToDouble()
        ? current.toInt().toString()
        : current.toString();

    Widget btn(IconData icon, bool disabled, VoidCallback onTap) {
      return InkWell(
        onTap: disabled ? null : onTap,
        borderRadius: tok.brFor('control'),
        child: Container(
          padding: EdgeInsets.all(tok.space('tight')),
          child: Icon(
            icon,
            size: 20,
            color: disabled ? tok.textFaint : tok.toneInk(tone),
          ),
        ),
      );
    }

    // RENDER-PLAN: label and control share a line when they fit; a long label
    // (or Android's 2.0x text) puts the control under it instead of pushing
    // it off the edge.
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      runSpacing: tok.space('tight'),
      children: [
        if (node['label'] != null)
          Padding(
            padding: EdgeInsets.only(right: tok.space('snug')),
            child: _maybeEditableText(
              context,
              display: StateResolver.resolveString(node['label'], state),
              style: tok.bodyStyle('md'),
              expr: node['label'],
              slot: 'label',
            ),
          ),
        Container(
          decoration: BoxDecoration(
            border: Border.all(color: tok.border),
            borderRadius: tok.brFor('control'),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              btn(Icons.remove, atMin, () => emit(current - step)),
              Container(
                constraints: const BoxConstraints(minWidth: 40),
                alignment: Alignment.center,
                child: Text(display, style: tok.bodyStyle('md')),
              ),
              btn(Icons.add, atMax, () => emit(current + step)),
            ],
          ),
        ),
      ],
    );
  }

  // ==========================================================================
  // COUNTER — a +/- on a number that lives in DATA, not behind a bind
  // ==========================================================================
  // Stepper writes a NAMED key: it takes `bind` and emits through _emitInput, so
  // it can only ever touch a $state/$local path. That leaves the single most
  // common shape in the corpus unexpressible — a number ON A ROW, incremented
  // per row: life totals, scores, tallies, reps, stock, points, votes. Every
  // generator hand-builds it out of Flex + Button + Stat + Button and re-derives
  // the payload wiring each time, which is ~12 nodes per counter and a fresh
  // chance to mis-shape `action_payload` on each one.
  //
  // Counter is the declarative form: a `value` to READ (any path, including
  // `$item.life`) and an `action_id` to FIRE. It never writes state itself —
  // the action does, server-side, so two people tapping at once still serialize
  // through the single writer. The dispatched payload is the node's
  // action_payload (resolved in row scope, so `{"id":"$item.id"}` carries the
  // row) merged with `delta` and `value`:
  //
  //   {"type":"Counter","value":"$item.life","action_id":"update_life",
  //    "action_payload":{"id":"$item.id"},"steps":[1,5],"min":0}
  //     → tap +5 → update_life {id: "p2", delta: 5, value: 45}
  //
  // `steps` is the quick-amount row (a Commander swing is rarely ±1, and a
  // tracker that can only step by one gets abandoned mid-game). The action
  // decides whether to honour `delta` (an array_increment_field with
  // by:"$action_payload.delta") or `value` (an array_update setting the field
  // outright); both are supplied so neither shape needs a second component.
  //
  // min/max CLAMP THE DELTA rather than blocking the tap: at life 2, "-5" sends
  // -2, not nothing. A control that silently ignores a press reads as broken.
  Widget _counter(BuildContext context) {
    final tok = t(context);
    final actionId = node['action_id'] as String?;
    final raw = StateResolver.resolve(node['value'], state);
    final current = raw is num
        ? raw.toDouble()
        : (double.tryParse('${raw ?? ''}'.trim()) ?? 0);
    final min = _optDouble(node['min']);
    final max = _optDouble(node['max']);
    final tone = node['tone'] as String? ?? 'accent';
    final size = node['size'] as String? ?? 'md';

    // `steps` lists the POSITIVE amounts offered; each gets a -/+ pair. `step`
    // stays supported as the single-amount spelling.
    final steps = <double>[];
    final declared = node['steps'];
    if (declared is List) {
      for (final s in declared) {
        final v = _optDouble(s);
        if (v != null && v.abs() > 0 && !steps.contains(v.abs())) {
          steps.add(v.abs());
        }
      }
    }
    if (steps.isEmpty) steps.add(_optDouble(node['step']) ?? 1);

    String fmt(double v) => v == v.roundToDouble()
        ? v.toInt().toString()
        : v.toStringAsFixed(2);

    void bump(double delta) {
      if (actionId == null || actionId.isEmpty) return;
      var next = current + delta;
      if (min != null && next < min) next = min;
      if (max != null && next > max) next = max;
      final applied = next - current;
      if (applied == 0) return;
      final basePayload = _resolvePayload(node['action_payload']);
      final payload = <String, dynamic>{
        if (basePayload is Map)
          ...basePayload.map((k, v) => MapEntry('$k', v))
        else if (basePayload != null)
          'id': basePayload,
        'delta': applied == applied.roundToDouble() ? applied.toInt() : applied,
        'value': next == next.roundToDouble() ? next.toInt() : next,
      };
      onAction?.call(actionId, payload);
    }

    final valueStyle = tok.statValueStyle(
      color: tok.textStrong,
      size: size == 'lg' ? 48 : (size == 'sm' ? 24 : 34),
    );

    Widget pill(double amount, bool negative) {
      final delta = negative ? -amount : amount;
      final atBound = negative
          ? (min != null && current <= min)
          : (max != null && current >= max);
      return _Pressable(
        ephemeral: ephemeral,
        pathKey: '$path#ctr${negative ? 'm' : 'p'}${fmt(amount)}',
        onTap: atBound ? null : () => bump(delta),
        builder: (_, __) => Container(
          padding: EdgeInsets.symmetric(
            horizontal: tok.space(size == 'sm' ? 'tight' : 'snug'),
            vertical: tok.space('tight'),
          ),
          constraints: const BoxConstraints(minWidth: 44),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: atBound ? tok.surfaceInset : tok.toneSoft(tone),
            borderRadius: tok.brFor('control'),
            border: Border.all(color: tok.hairline),
          ),
          child: Text(
            '${negative ? '−' : '+'}${fmt(amount)}',
            style: tok.bodyStyle(
              size == 'sm' ? 'sm' : 'md',
              weight: 'semibold',
              color: atBound ? tok.textFaint : tok.toneText(tone),
            ),
          ),
        ),
      );
    }

    final label = StateResolver.resolveString(node['label'], state);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (label.isNotEmpty) ...[
          Text(
            label,
            style: tok.bodyStyle('sm', color: tok.textMuted),
            textAlign: TextAlign.center,
          ),
          SizedBox(height: tok.space('xtight')),
        ],
        Text(fmt(current), style: valueStyle, textAlign: TextAlign.center),
        SizedBox(height: tok.space('tight')),
        // Largest amount outermost, so the row reads −5 −1 +1 +5 and the
        // one-tap controls sit closest to the number they change.
        Wrap(
          alignment: WrapAlignment.center,
          spacing: tok.space('tight'),
          runSpacing: tok.space('tight'),
          children: [
            for (final s in steps.reversed) pill(s, true),
            for (final s in steps) pill(s, false),
          ],
        ),
      ],
    );
  }

  // ==========================================================================
  // MATRIX — a value per PAIR of records
  // ==========================================================================
  // Some facts are not about a row, they are about two rows: damage Alex dealt
  // Sam, head-to-head record, who owes whom, how one member rated another. The
  // platform could express a value per row (List) and a value derived across all
  // rows (derived_keys, Settlement) but nothing per PAIR, so these apps either
  // shipped without the feature or hand-built an N² wall of Buttons that only
  // works for a fixed, named cast — the "a separate static tab per named person"
  // shape doctrine forbids, arrived at from the other direction.
  //
  // Storage is a FLAT array of {row_key, col_key, value_field} records, not a
  // nested map, so it stays an ordinary durable collection: an action can
  // upsert one cell, `own_only` still scopes it, and adding a player doesn't
  // rewrite a nested blob. The component only READS that array and fires an
  // action per tap; it holds no state of its own beyond which delta is armed.
  //
  //   {"type":"Matrix","rows_source":"$state.players","label_field":"name",
  //    "values_source":"$state.cmd_damage","row_key":"from","col_key":"to",
  //    "action_id":"deal_damage","steps":[1,3],"highlight_at":21}
  //
  // Deliberately NOT a replacement for Settlement. Settlement DERIVES its pairs
  // from a flat ledger of expenses (net balances → greedy minimal transfers);
  // the pairs are a computed result and there is nothing for a user to enter
  // cell by cell. Matrix is for pair values that are ENTERED. Pointing a Matrix
  // at expenses would be a worse Settlement.
  Widget _matrix(BuildContext context) {
    final tok = t(context);

    final labelField = (node['label_field'] ?? 'name').toString();
    final idField = (node['id_field'] ?? 'id').toString();
    final rowLabelField = (node['row_label_field'] ?? labelField).toString();
    final colLabelField = (node['col_label_field'] ?? labelField).toString();
    final rowIdField = (node['row_id_field'] ?? idField).toString();
    final colIdField = (node['col_id_field'] ?? idField).toString();

    List<Map> recs(dynamic src) =>
        StateResolver.resolveList(src, state).whereType<Map>().toList();

    final rowRecs = recs(node['rows_source']);
    // A square matrix over one population is the common case (everyone vs
    // everyone), so cols_source defaults to rows_source rather than to empty.
    final colRecs = node['cols_source'] == null
        ? rowRecs
        : recs(node['cols_source']);

    final rowKey = (node['row_key'] ?? 'from').toString();
    final colKey = (node['col_key'] ?? 'to').toString();
    final valueField = (node['value_field'] ?? 'value').toString();
    final actionId = node['action_id'] as String?;
    final tone = node['tone'] as String? ?? 'accent';
    final allowSelf = '${node['self'] ?? 'blank'}' == 'allow';
    final highlightAt = _optDouble(node['highlight_at']);
    final showTotals = node['row_total'] == true;
    final min = _optDouble(node['min']);
    final max = _optDouble(node['max']);

    // EMPTY when there is no cell a person could ever tap — not merely when a
    // source is empty. On a SQUARE matrix (cols defaulting to rows) every cell
    // of a one-row grid is the self-diagonal, which is inert by construction,
    // so a single seat rendered a 1x1 table whose only cell was a "·" and a Σ
    // of 0: a header, a grid, and nothing to do, in place of the empty state
    // that says "add a second player". Counting tappable pairs gets the square
    // case (needs 2) and an explicitly-crossed one (two different populations,
    // where 1x1 is perfectly meaningful) right from the same rule.
    final tappablePairs = allowSelf
        ? rowRecs.length * colRecs.length
        : [
            for (final r in rowRecs)
              for (final c in colRecs)
                if ('${r[rowIdField] ?? ''}' != '${c[colIdField] ?? ''}') 1,
          ].length;

    if (tappablePairs == 0) {
      if (_pendingSource(context, node['rows_source'])) {
        return _skeletonRows(tok, rows: 3);
      }
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }

    // Flat pair records → {rowId|colId: value}. Later records win, so an
    // append-only log and an upserted table both read correctly.
    final cellValues = <String, double>{};
    for (final v in StateResolver.resolveList(
      node['values_source'],
      state,
    ).whereType<Map>()) {
      final r = '${v[rowKey] ?? ''}';
      final c = '${v[colKey] ?? ''}';
      if (r.isEmpty || c.isEmpty) continue;
      final raw = v[valueField];
      cellValues['$r|$c'] = raw is num
          ? raw.toDouble()
          : (double.tryParse('${raw ?? ''}') ?? 0);
    }

    final steps = <double>[];
    final declared = node['steps'];
    if (declared is List) {
      for (final s in declared) {
        final d = _optDouble(s);
        if (d != null && d.abs() > 0 && !steps.contains(d.abs())) {
          steps.add(d.abs());
        }
      }
    }
    if (steps.isEmpty) steps.add(_optDouble(node['step']) ?? 1);

    // Which delta a cell tap applies. Signed, and renderer-owned: it is a
    // pointer mode, not app data — nothing in the AST can name it, and two
    // people arming different amounts must not fight over one shared key.
    final armedKey = '$path#mdelta';
    final options = <double>[for (final s in steps) s, for (final s in steps) -s];
    var armedIdx = ephemeral.get<int>(armedKey, 0);
    if (armedIdx < 0 || armedIdx >= options.length) armedIdx = 0;
    final armed = options[armedIdx];

    String short(dynamic raw) {
      final s = '${raw ?? ''}'.trim();
      if (s.isEmpty) return '–';
      final first = s.split(RegExp(r'\s+')).first;
      return first.length <= 9 ? first : '${first.substring(0, 8)}…';
    }

    String fmt(double v) =>
        v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

    const cellW = 54.0;
    const labelW = 96.0;
    final cellH = 44.0;

    void tap(Map rowRec, Map colRec, double currentValue) {
      if (actionId == null || actionId.isEmpty) return;
      var next = currentValue + armed;
      if (min != null && next < min) next = min;
      if (max != null && next > max) next = max;
      final applied = next - currentValue;
      if (applied == 0) return;
      final base = _resolvePayload(node['action_payload']);
      final rid = '${rowRec[rowIdField] ?? ''}';
      final cid = '${colRec[colIdField] ?? ''}';
      onAction?.call(actionId, <String, dynamic>{
        if (base is Map) ...base.map((k, v) => MapEntry('$k', v)),
        'row_id': rowRec[rowIdField],
        'col_id': colRec[colIdField],
        // Composite cell id, so storing a cell stays a ONE-STEP array op:
        // array_upsert match_key "id", match_value "$action_payload.pair_id".
        // Without it an author needs a two-key match the action layer has no
        // spelling for, and reaches for a nested map — which breaks per-cell
        // upsert and own_only scoping. Same trick, same reason, as
        // AvailabilityGrid's mark_id.
        'pair_id': '$rid|$cid',
        'row_label': rowRec[rowLabelField],
        'col_label': colRec[colLabelField],
        'delta': applied == applied.roundToDouble() ? applied.toInt() : applied,
        'value': next == next.roundToDouble() ? next.toInt() : next,
      });
    }

    // maxLines: 1 matters as much as the ellipsis — a Text with overflow set
    // but no line cap still WRAPS first and only ellipsizes the last line, so a
    // two-word column label grew the header row and pushed the grid down.
    Widget headerCell(String text, double w) => SizedBox(
      width: w,
      child: Text(
        text,
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: tok.bodyStyle('xs', weight: 'semibold', color: tok.textMuted),
      ),
    );

    Widget cell(Map rowRec, Map colRec, int ri, int ci) {
      final rid = '${rowRec[rowIdField] ?? ri}';
      final cid = '${colRec[colIdField] ?? ci}';
      final isSelf = !allowSelf && rid == cid;
      final v = cellValues['$rid|$cid'] ?? 0;

      if (isSelf) {
        return SizedBox(
          width: cellW,
          height: cellH,
          child: Center(
            child: Text('·', style: tok.bodyStyle('md', color: tok.textFaint)),
          ),
        );
      }

      final hot = highlightAt != null && v >= highlightAt;
      final empty = v == 0;
      return SizedBox(
        width: cellW,
        height: cellH,
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: _Pressable(
            ephemeral: ephemeral,
            pathKey: '$path#mc/$rid/$cid',
            onTap: actionId == null ? null : () => tap(rowRec, colRec, v),
            builder: (_, __) => Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: hot
                    ? tok.toneSoft('danger')
                    : (empty ? tok.surfaceInset : tok.toneSoft(tone)),
                borderRadius: tok.brFor('control'),
                border: Border.all(
                  color: hot ? tok.toneColor('danger') : tok.hairline,
                ),
              ),
              child: Text(
                empty ? '–' : fmt(v),
                style: tok.bodyStyle(
                  'sm',
                  weight: 'semibold',
                  color: empty
                      ? tok.textFaint
                      : (hot ? tok.toneText('danger') : tok.toneText(tone)),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final table = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header: the corner cell names the reading direction, because a
        // pairwise grid is ambiguous without it — "row dealt column" and
        // "column dealt row" are different apps.
        //
        // BOTTOM-ALIGNED, and the corner is allowed two lines. The corner label
        // is the longest string in the header and the only one that can wrap;
        // with the default top alignment it grew the row and left the column
        // labels floating at the top while its own second line ran on below
        // them, so nothing lined up with the columns it labelled.
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            SizedBox(
              width: labelW,
              child: Text(
                StateResolver.resolveString(node['corner_label'], state).isEmpty
                    ? '↓ / →'
                    : StateResolver.resolveString(node['corner_label'], state),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: tok.bodyStyle('xs', color: tok.textFaint),
              ),
            ),
            for (final c in colRecs)
              headerCell(short(c[colLabelField]), cellW),
            if (showTotals) headerCell('Σ', cellW),
          ],
        ),
        SizedBox(height: tok.space('xtight')),
        for (var ri = 0; ri < rowRecs.length; ri++)
          Row(
            children: [
              SizedBox(
                width: labelW,
                child: Text(
                  '${rowRecs[ri][rowLabelField] ?? ''}',
                  // Same line cap as the header: a wrapped row label would grow
                  // that row taller than its 44px cells and shear the grid.
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tok.bodyStyle('sm', color: tok.textStrong),
                ),
              ),
              for (var ci = 0; ci < colRecs.length; ci++)
                cell(rowRecs[ri], colRecs[ci], ri, ci),
              if (showTotals)
                SizedBox(
                  width: cellW,
                  height: cellH,
                  child: Center(
                    child: Text(
                      fmt(() {
                        var sum = 0.0;
                        final rid = '${rowRecs[ri][rowIdField] ?? ri}';
                        for (var ci = 0; ci < colRecs.length; ci++) {
                          final cid = '${colRecs[ci][colIdField] ?? ci}';
                          if (!allowSelf && rid == cid) continue;
                          sum += cellValues['$rid|$cid'] ?? 0;
                        }
                        return sum;
                      }()),
                      style: tok.bodyStyle(
                        'sm',
                        weight: 'bold',
                        color: tok.textStrong,
                      ),
                    ),
                  ),
                ),
            ],
          ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Delta picker. Shown whenever the grid is interactive: without a
        // visible armed amount, a tap that adds 1 and a tap that subtracts 3
        // are indistinguishable before the fact, and there is no room in a
        // 54px cell for a -/+ pair.
        if (actionId != null && actionId.isNotEmpty) ...[
          Wrap(
            spacing: tok.space('tight'),
            runSpacing: tok.space('xtight'),
            children: [
              for (var i = 0; i < options.length; i++)
                _Pressable(
                  ephemeral: ephemeral,
                  pathKey: '$path#marm$i',
                  onTap: () => ephemeral.set(armedKey, i),
                  builder: (_, __) => Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: tok.space('snug'),
                      vertical: tok.space('xtight'),
                    ),
                    decoration: BoxDecoration(
                      color: i == armedIdx ? tok.toneColor(tone) : tok.surface,
                      borderRadius: tok.brFor('pill'),
                      border: Border.all(
                        color: i == armedIdx
                            ? tok.toneColor(tone)
                            : tok.hairline,
                      ),
                    ),
                    child: Text(
                      '${options[i] < 0 ? '−' : '+'}${fmt(options[i].abs())}',
                      style: tok.bodyStyle(
                        'sm',
                        weight: 'semibold',
                        color: i == armedIdx
                            ? tok.onTone(tone)
                            : tok.textMuted,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          SizedBox(height: tok.space('snug')),
        ],
        // Wide populations scroll sideways rather than crushing the cells:
        // a 6-player grid is 420px of cells and will not fit a phone.
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: table,
        ),
      ],
    );
  }

  Widget _slider(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final raw = StateResolver.resolveBind(bind, state);
    final min = _optDouble(node['min']) ?? 0;
    final max = _optDouble(node['max']) ?? 100;
    final value = (raw is num ? raw.toDouble() : min)
        .clamp(min, max)
        .toDouble();
    final tone = node['tone'] as String? ?? 'accent';
    // DRAGGING IS RENDERER-OWNED. onChanged fires once per pointer frame, so
    // writing through on every tick sent ~60 channel messages a second for one
    // gesture and raced each echo back against the next frame. The in-flight
    // position is exactly the "animation progress" the doctrine puts in the
    // renderer: nothing in the AST can read it, it dies with the widget, and
    // only the RELEASED value is state anyone else cares about.
    final dragKey = '$path#drag';
    final dragValue = ephemeral.get<double?>(dragKey, null)?.clamp(min, max).toDouble();
    return _finiteWidth(
      context,
      SliderTheme(
        data: SliderThemeData(
          activeTrackColor: tok.toneColor(tone),
          thumbColor: tok.toneColor(tone),
          inactiveTrackColor: tok.surfaceInset,
        ),
        child: Slider(
          value: dragValue ?? value,
          min: min,
          max: max,
          onChanged: (v) => ephemeral.set(dragKey, v),
          onChangeEnd: (v) {
            // Drop the local override FIRST so the next frame paints from the
            // authoritative value; the commit follows immediately.
            ephemeral.set(dragKey, null);
            onAction?.call('__input_update__', {
              'bind': normalized,
              'value': v,
            });
          },
        ),
      ),
    );
  }

  // DatePicker: a control that writes an ISO-8601 string to its $local bind.
  //   "mode": "date" (default) | "time" | "datetime"
  //   For "time"/"datetime", "minute_interval" (default 30) sets the granularity —
  //   ANY positive value works (15, 30, 60, 90…). The renderer GENERATES the time
  //   slots, so the AST stays one node with no baked options array. Optional
  //   "min_time"/"max_time" ("HH:mm") bound the slots (default 00:00..23:59).
  // Stored value (always ISO-8601, so it sorts and feeds the date/time formatters):
  //   date     → ISO at midnight, display with "$x | date:long".
  //   datetime → full ISO date+time, display with "$x | date:long" + "$x | date:time".
  //   time     → full ISO on a FIXED sentinel date (2000-01-01) so time-only values
  //              sort by clock-time; display with "$x | date:time" ("3:15 PM").
  Widget _datePicker(BuildContext context) {
    final tok = t(context);
    final mode = (node['mode'] as String? ?? 'date').toLowerCase();
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final current = StateResolver.resolveBindString(bind, state);
    final parsed = DateTime.tryParse(current);
    // Datetime values are stored as UTC instants for server-side reminders, but
    // every picker interaction must use the viewer's local wall time. Otherwise
    // editing a 7 PM reminder could reopen on its UTC hour.
    final pickerValue = mode == 'datetime' ? parsed?.toLocal() : parsed;
    final placeholder = StateResolver.resolveString(node['placeholder'], state);

    final IconData icon;
    final String label;
    if (mode == 'time') {
      icon = Icons.schedule;
      label = parsed != null
          ? Formatters.apply(current, 'date:time')
          : (placeholder.isEmpty ? 'Select a time' : placeholder);
    } else if (mode == 'datetime') {
      icon = Icons.event;
      label = parsed != null
          ? '${Formatters.apply(current, 'date:long')} · ${Formatters.apply(current, 'date:time')}'
          : (placeholder.isEmpty ? 'Select date & time' : placeholder);
    } else {
      icon = Icons.calendar_today;
      label = parsed != null
          ? Formatters.apply(current, 'date:long')
          : (placeholder.isEmpty ? 'Select a date' : placeholder);
    }

    // The icon and the words in a Wrap: a wide body face at the largest text,
    // squeezed beside a button in a narrow row, puts the words under the icon
    // rather than running off the button (OutlinedButton.icon's own row does
    // not let its label shrink). A Wrap, not a LayoutBuilder, so a parent that
    // measures its children still can.
    return OutlinedButton(
      onPressed: () => _runDateTimeFlow(context, mode, pickerValue, normalized),
      style: OutlinedButton.styleFrom(
        foregroundColor: tok.textStrong,
        side: BorderSide(color: tok.border),
        shape: RoundedRectangleBorder(borderRadius: tok.brFor('control')),
        padding: EdgeInsets.symmetric(
          horizontal: tok.space('snug'),
          vertical: tok.space('snug'),
        ),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Icon(icon, size: 16, color: tok.accentInk),
          Text(label, style: tok.bodyStyle('md'), maxLines: 2, overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }

  // "2026-10-24" – the calendar day, with no clock and no zone.
  String _isoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _runDateTimeFlow(
    BuildContext context,
    String mode,
    DateTime? parsed,
    String normalized,
  ) async {
    final now = DateTime.now();

    if (mode == 'time') {
      final tm = await _pickTimeSlot(context, parsed);
      if (tm != null) {
        // Fixed sentinel date so time-only values sort purely by clock-time.
        final v = DateTime(2000, 1, 1, tm.hour, tm.minute);
        _emitInput(normalized, v.toIso8601String());
      }
      return;
    }

    final date = await showDatePicker(
      context: context,
      useRootNavigator: _ModalScope.useRootNavigator(context),
      initialDate: parsed ?? now,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 10),
    );
    if (date == null) return;

    if (mode == 'datetime') {
      if (!context.mounted) return;
      final tm = await _pickTimeSlot(context, parsed);
      final v = DateTime(
        date.year,
        date.month,
        date.day,
        tm?.hour ?? 0,
        tm?.minute ?? 0,
      );
      // A scheduled reminder needs an absolute instant, not a timezone-less
      // wall-clock string. Convert the device-local choice to UTC so the server
      // reminder worker parses and fires it at the time the user selected.
      _emitInput(normalized, v.toUtc().toIso8601String());
    } else {
      // A DATE is a date: "2026-10-24", the ISO date the doctrine promises.
      // F73 (Journey 63): it wrote the device's midnight as a timestamp
      // ("2026-10-24T00:00:00.000"), and a run club joining it to its meet
      // time stored "2026-10-24T00:00:00.000T08:00:00" – a run that read as
      // Today and sorted nowhere.
      _emitInput(normalized, _isoDate(date));
    }
  }

  // Bottom-sheet list of generated time slots at "minute_interval" granularity
  // between min_time and max_time. Returns the chosen TimeOfDay, or null. No baked
  // options — slots are generated, so 15-min, hourly, or any interval just works.
  Future<TimeOfDay?> _pickTimeSlot(BuildContext context, DateTime? current) {
    final tok = t(context);
    final interval = (_optInt(node['minute_interval']) ?? 30).clamp(1, 720);
    final start = _hmToMinutes(node['min_time'], 0);
    final end = _hmToMinutes(node['max_time'], 23 * 60 + 59);
    final curMin = current != null ? current.hour * 60 + current.minute : null;

    final slots = <int>[];
    for (var m = start; m <= end; m += interval) {
      slots.add(m);
    }

    Widget slotList(BuildContext ctx) => ListView(
      shrinkWrap: true,
      padding: EdgeInsets.symmetric(vertical: tok.space('snug')),
      children: [
        for (final m in slots)
          ListTile(
            dense: true,
            selected: curMin != null && curMin == m,
            selectedColor: tok.accentInk,
            title: Text(_fmtClock(m ~/ 60, m % 60), style: tok.bodyStyle('md')),
            onTap: () =>
                Navigator.pop(ctx, TimeOfDay(hour: m ~/ 60, minute: m % 60)),
          ),
      ],
    );

    // Desktop/web get a centered dialog (a bottom sheet spanning a wide window
    // feels wrong); touch phones get the bottom sheet.
    if (kIsWeb || isWide(context)) {
      return showDialog<TimeOfDay>(
        context: context,
        useRootNavigator: _ModalScope.useRootNavigator(context),
        builder: (ctx) => Dialog(
          backgroundColor: tok.surface,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320, maxHeight: 440),
            child: slotList(ctx),
          ),
        ),
      );
    }

    return showAdaptiveSheet<TimeOfDay>(
      context: context,
      useRootNavigator: _ModalScope.useRootNavigator(context),
      backgroundColor: tok.surface,
      maxWidth: 360,
      maxHeight: 460,
      sheetShape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(child: slotList(ctx)),
    );
  }

  int _hmToMinutes(dynamic v, int fallback) {
    if (v is String && v.contains(':')) {
      final p = v.split(':');
      final h = int.tryParse(p[0].trim());
      final m = int.tryParse(p[1].trim());
      if (h != null && m != null) return (h * 60 + m).clamp(0, 23 * 60 + 59);
    }
    return fallback;
  }

  String _fmtClock(int h, int m) {
    final hr = h % 12 == 0 ? 12 : h % 12;
    final mm = m.toString().padLeft(2, '0');
    return '$hr:$mm ${h < 12 ? 'AM' : 'PM'}';
  }

  // Rating: tappable star row; writes an integer (1..max) to its $local bind.
  Widget _rating(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    // A Rating is either an INPUT (bind to $local) or a read-only DISPLAY (a
    // `value` source, e.g. $item.difficulty inside a List). `value` wins when set.
    final hasValue = node.containsKey('value');
    final raw = hasValue
        ? StateResolver.resolve(node['value'], state)
        : StateResolver.resolveBind(bind, state);
    final value = raw is num
        ? raw.toInt()
        : (int.tryParse('${raw ?? ''}') ?? 0);
    final max = _optInt(node['max']) ?? 5;
    final tone = node['tone'] as String? ?? 'warning';
    final readOnly = node['readonly'] == true || hasValue;
    // RENDER-PLAN: five 26px stars need ~150px, and a Rating placed beside a
    // label in a narrow cell (125px on a small phone) ran off the edge. The
    // stars shrink to fit instead — icons do not grow with the text size, so
    // scaling them down costs no legibility, and taps still land per star.
    //
    // MANUAL-LIFECYCLE-AUDIT F39: the stars were bare GestureDetectors – a
    // screen reader heard nothing and a keyboard could not reach them. The
    // group says what it rates and the current value; each star is a
    // focusable button named for what it gives ("4 stars"), selected up to
    // the value. A read-only rating is one line ("3 of 5 stars").
    Widget star(int i) => Padding(
          padding: EdgeInsets.only(right: tok.space('xtight')),
          child: Icon(
            i <= value ? Icons.star_rounded : Icons.star_outline_rounded,
            size: 26,
            color: i <= value ? tok.toneInk(tone) : tok.textFaint,
          ),
        );
    return Semantics(
      container: true,
      label: 'Rating',
      value: '$value of $max stars',
      excludeSemantics: readOnly,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 1; i <= max; i++)
              readOnly
                  ? star(i)
                  : Semantics(
                      button: true,
                      selected: i <= value,
                      label: i == 1 ? '1 star' : '$i stars',
                      onTap: () => _emitInput(normalized, i),
                      excludeSemantics: true,
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => _emitInput(normalized, i),
                        child: star(i),
                      ),
                    ),
          ],
        ),
      ),
    );
  }

  // SegmentedControl: a pill of mutually-exclusive options; writes the chosen
  // value to its $local bind (and fires action_id, like Select).
  Widget _segmentedControl(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final current = StateResolver.resolveBindString(bind, state);
    final options = _resolveOptions();

    // THE ONE SWITCH (DESIGN-SYSTEM.md, pattern 4): a page's segmented
    // control is `MimiSwitch` in the event's colours, not a copy of it. It
    // shares the width while every label fits at its own size, and scrolls
    // sideways – full words, the chosen one in view – when they don't (the
    // walk, Journey 65: a run club's five pace groups were cut to "All p…"
    // on a 390 device). Under an unbounded width (a horizontal scroller) it
    // hugs its labels.
    return LayoutBuilder(
      builder: (context, constraints) => _finiteWidth(
        context,
        MimiSwitch<String>(
          value: current,
          tokens: tok,
          expand: constraints.maxWidth.isFinite,
          segments: [
            for (final o in options)
              MimiSegment<String>(
                o['value']?.toString() ?? '',
                StateResolver.resolveString(o['label'], state),
              ),
          ],
          onChanged: (v) => _emitInput(normalized, v),
        ),
      ),
    );
  }

  // Countdown: days until (or since) a target date. Pure presentation — the
  // target is data, the "now" is read live at render via $now/DateTime.now().
  Widget _countdown(BuildContext context) {
    final tok = t(context);
    final target = StateResolver.resolve(node['to'], state);
    final days = Formatters.daysUntil(target, rendererNow(context));
    // UX-AUDIT L1: A COUNTDOWN STANDS DOWN ONCE ITS DATE HAS PASSED. It read
    // "3 · days ago" under "until we start" on every finished event, which is
    // the memory the page becomes opening on a stale promise. No page in the
    // corpus counts up, and one that wants to say how long ago something was
    // says it with "| date" instead.
    if (days < 0) return const SizedBox.shrink();
    // WALK 2026-10-09 F06: nor while the event is called off – "15 days until
    // doors open" under the call-off line told a guest to come.
    if (_calledOffForViewer(state)) return const SizedBox.shrink();
    final on = SurfaceScope.of(context);
    final label = StateResolver.resolveString(node['label'], state);
    final tone = node['tone'] as String?;
    final valueColor = on
        ? tok.onAccent
        : (tone != null ? tok.toneInk(tone) : tok.accentInk);
    final unit = days.abs() == 1 ? 'day' : 'days';
    // A custom label must not COST the unit: "until start" under a bare "1"
    // reads as a glitch (one WHAT?). Fold the unit into the authored label:
    //   • label already names a time unit ("days to goal") → unchanged;
    //   • prepositional label ("until start", "Before doors") → "$unit $label"
    //     with the label's leading capital lowered → "day until start";
    //   • noun/caption label ("Next meeting", "🎂 Birthday") → "$unit · $label"
    //     — a grammatical splice there would read as word salad.
    final lower = label.toLowerCase();
    final labelHasUnit = RegExp(
      r'\b(day|days|hr|hrs|hour|hours|week|weeks|min|mins|minute|minutes)\b',
    ).hasMatch(lower);
    final prepositional = RegExp(
      r'^(until|till|til|to|before|left|remaining)\b',
    ).hasMatch(lower);
    String withUnit(String l) {
      if (labelHasUnit) return l;
      if (prepositional) {
        final eased = l[0].toUpperCase() == l[0]
            ? l[0].toLowerCase() + l.substring(1)
            : l;
        return '$unit $eased';
      }
      return '$unit · $l';
    }

    // WALK (Sep 23 2026): ON THE DAY a label that counts TOWARD something has
    // nothing left to count – "Today" over "until tacos", "days until tacos"
    // or a second "today". Only a name ("🎂 Birthday", "Next meeting") still
    // reads under it. The owner editing the page keeps the caption, or the
    // label could not be reached on the day.
    final editing = EditScope.of(context) &&
        _hostViewer(state);
    final caption = days > 0
        ? (label.isEmpty ? '$unit to go' : withUnit(label))
        : (label.isEmpty || ((prepositional || labelHasUnit) && !editing) ? '' : label);
    // COMPONENT-CONTRACT-PLAN §5: the countdown's look – the number (the
    // default), the number in a tile of the event's colour, or one line of
    // words. The same count to the same day in every look.
    final look = partPreset(node);
    if (look == 'line') {
      final words = days == 0 ? (caption.isEmpty ? 'Today' : 'Today · $caption') : '$days $caption';
      return Text(
        words,
        textAlign: Variants.textAlign(node['align'] as String?),
        style: tok.bodyStyle('md', weight: 'semibold', color: on ? tok.onAccent : null),
      );
    }
    if (look == 'tile') {
      return Container(
        padding: tok.pad('normal'),
        decoration: BoxDecoration(color: tok.accent, borderRadius: tok.brFor('card')),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(days == 0 ? 'Today' : '$days', style: tok.statValueStyle(color: tok.onAccent)),
            if (caption.isNotEmpty) ...[
              SizedBox(height: tok.space('xtight')),
              Text(caption, textAlign: TextAlign.center, style: tok.bodyStyle('sm', color: tok.onAccentMuted)),
            ],
          ],
        ),
      );
    }

    // ALIGN (Sep 23 2026): in a centred hero the countdown sat alone on the
    // left, under a centred title, pitch and date.
    final alignProp = node['align'] as String?;
    final textAlign = Variants.textAlign(alignProp);
    final cross = switch (alignProp) {
      'center' => CrossAxisAlignment.center,
      'right' || 'end' => CrossAxisAlignment.end,
      _ => CrossAxisAlignment.start,
    };
    return Column(
      crossAxisAlignment: cross,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          days == 0 ? 'Today' : days.abs().toString(),
          textAlign: textAlign,
          // Numeric style (crisp digits even under decorative display faces);
          // a lone countdown keeps its accent — one emphasis, not a rainbow.
          style: tok.statValueStyle(color: valueColor),
        ),
        if (caption.isNotEmpty) ...[
          SizedBox(height: tok.space('xtight')),
          _maybeEditableText(
            context,
            display: caption,
            style: tok.bodyStyle('sm', color: tok.mutedContent(on)),
            align: alignProp == null ? null : textAlign,
            expr: node['label'],
            slot: 'label',
          ),
        ],
      ],
    );
  }

  // Gauge: a radial progress dial with a centered value. {value, min?, max?,
  // label?, unit?, tone?, size?}. Pure presentation over a bound number.
  Widget _gauge(BuildContext context) {
    final tok = t(context);
    final value = _numProp(node['value'], 0);
    final min = _numProp(node['min'], 0);
    final max = _numProp(node['max'], 100);
    final span = max - min;
    final pct = span == 0 ? 0.0 : ((value - min) / span).clamp(0.0, 1.0);
    final tone = node['tone'] as String? ?? 'accent';
    final label = StateResolver.resolveString(node['label'], state);
    final unit = StateResolver.resolveString(node['unit'], state);
    final size = _optDouble(node['size']) ?? 140;
    final on = SurfaceScope.of(context);
    final shown = value == value.roundToDouble()
        ? value.toInt().toString()
        : value.toStringAsFixed(1);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: size,
          height: size,
          child: Stack(
            alignment: Alignment.center,
            children: [
              SizedBox(
                width: size,
                height: size,
                child: CircularProgressIndicator(
                  value: pct,
                  strokeWidth: 12,
                  backgroundColor: tok.surfaceInset,
                  valueColor: AlwaysStoppedAnimation(tok.toneColor(tone)),
                ),
              ),
              // Live value + unit. The value is dynamic (not editable); the unit
              // is owner-authored text, so it's split into its own editable slot
              // when present. Plain Row (NOT baseline-aligned — a DecoratedBox
              // edit affordance has no text baseline and would assert).
              // RENDER-PLAN part 2: the ring is a fixed size and the number
              // grows with the text, so at iOS's 3.1x it ran past the ring. It
              // scales down to sit inside the stroke instead; a number drawn
              // at h2 has room to shrink before it stops reading.
              Padding(
                padding: const EdgeInsets.all(16),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        shown,
                        style: tok.headingStyle(
                          'h2',
                          color: on ? tok.onAccent : null,
                        ),
                      ),
                      if (unit.isNotEmpty)
                        _maybeEditableText(
                          context,
                          display: unit,
                          style: tok.headingStyle(
                            'h2',
                            color: on ? tok.onAccent : null,
                          ),
                          expr: node['unit'],
                          slot: 'unit',
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        if (label.isNotEmpty) ...[
          SizedBox(height: tok.space('tight')),
          _maybeEditableText(
            context,
            display: label,
            style: tok.bodyStyle('sm', color: tok.mutedContent(on)),
            expr: node['label'],
            slot: 'label',
          ),
        ],
      ],
    );
  }

  // Map: a real interactive map (Geoapify raster tiles via our server-side proxy,
  // so the API key never ships to clients). markers: [{lat, lng|lon, label?, tone?,
  // ...record}] — pins are placed on actual geography, the camera auto-fits them, a
  // "you are here" pin shows when device coords are available, and a Directions
  // button deep-links to the OS maps app. Markers without usable coords are dropped
  // and noted (no more 0,0 poisoning the view). If tiles fail/throttle, the map keeps
  // whatever tiles it has and shows a "temporarily unavailable" note — it never swaps
  // to a different map.
  Widget _map(BuildContext context) {
    final tok = t(context);
    final raw = StateResolver.resolveList(
      node['markers'],
      state,
    ).whereType<Map>().toList();
    // COMPONENT-CONTRACT-PLAN §5: the map's look sets its height – a card
    // (the default), a short wide strip or a tall map. A height the page
    // declares still wins; the pins and who sees the address never change.
    final height = _optDouble(node['height']) ??
        switch (partPreset(node)) {
          'wide' => 180.0,
          'tall' => 440.0,
          _ => 280.0,
        };
    final style = (node['style'] as String?) ?? 'osm-bright';
    final actionId = node['action_id'] as String?;

    double? coord(dynamic v) =>
        v is num ? v.toDouble() : double.tryParse('${v ?? ''}');

    final points = <LatLng>[];
    final markers = <Marker>[];
    var dropped = 0;
    for (final m in raw) {
      final lat = coord(m['lat']);
      final lng = coord(m['lng'] ?? m['lon']);
      // Drop unusable / null-island / out-of-range coords rather than letting
      // them distort the view.
      if (lat == null ||
          lng == null ||
          lat.abs() > 90 ||
          lng.abs() > 180 ||
          (lat == 0 && lng == 0)) {
        dropped++;
        continue;
      }
      final pt = LatLng(lat, lng);
      points.add(pt);
      final tone = m['tone'] as String? ?? 'accent';
      final label = StateResolver.resolveString(m['label'], state);
      final rec = Map<String, dynamic>.from(m);
      markers.add(
        Marker(
          point: pt,
          width: 180,
          // Tall enough for the label pill + the 30px pin without clipping (a
          // tight 56 overflowed the pill by a few px at some text scales).
          height: 68,
          alignment: Alignment.bottomCenter,
          child: GestureDetector(
            onTap: actionId == null
                ? null
                : () => onAction?.call(actionId, rec),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (label.isNotEmpty)
                  Container(
                    padding: tok.padSymmetric(h: 'tight', v: 'xtight'),
                    decoration: BoxDecoration(
                      color: tok.surface,
                      borderRadius: tok.brFor('pill'),
                      border: Border.all(color: tok.hairline),
                    ),
                    // Map-pin chrome: pin the label to the base text size so a
                    // large OS font scale (common on native mobile) can't grow
                    // the pill past the marker's fixed height and clip it.
                    child: MediaQuery.withNoTextScaling(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tok.bodyStyle('xs', weight: 'bold'),
                      ),
                    ),
                  ),
                Icon(Icons.place, size: 30, color: tok.toneInk(tone)),
              ],
            ),
          ),
        ),
      );
    }

    // "You are here" from the device coords the client sends at join.
    final meLat = _optDouble(
      StateResolver.resolve(r'$local.__device_lat__', state),
    );
    final meLng = _optDouble(
      StateResolver.resolve(r'$local.__device_lon__', state),
    );
    final me = (meLat != null && meLng != null) ? LatLng(meLat, meLng) : null;

    if (points.isEmpty && me == null) {
      return _finiteWidth(
        context,
        Container(
          height: height,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: tok.surfaceInset,
            borderRadius: tok.brFor('card'),
            border: Border.all(color: tok.border),
          ),
          child: Text(
            'No locations',
            style: tok.bodyStyle('sm', color: tok.textFaint),
          ),
        ),
      );
    }

    return _finiteWidth(
      context,
      _MapView(
        height: height,
        tileUrl: '${Config.tilesBase}/$style/{z}/{x}/{y}.png',
        markers: markers,
        me: me,
        meColor: tok.accent,
        accent: tok.accent,
        surface: tok.surface,
        textColor: tok.textStrong,
        radius: tok.brFor('card'),
        // Frame to the CONTENT markers only — never let "you are here" drag the
        // camera (a trip's stops are in Lisbon; your home in the US shouldn't
        // zoom the map out to the whole ocean). The me-pin still shows, just
        // off-screen when it's far from the stops.
        points: points,
        directionsTarget: points.isNotEmpty ? points.first : me,
        droppedNote: dropped > 0
            ? "$dropped location${dropped == 1 ? '' : 's'} couldn't be placed"
            : null,
      ),
    );
  }

  // ==========================================================================
  // MAPPICKER — tap-to-pick a location. The map interaction is renderer-owned;
  // the ONLY output is the picked coordinate, written to "bind" as
  // {lat, lon} (a $local key, like any input). Read it in an action via
  // $local.<key>.lat / .lon — e.g. stamp it onto a record on save.
  //   {"type":"MapPicker","bind":"$local.spot"}
  // Optional: height, style (same tile styles as Map), zoom.
  // ==========================================================================
  Widget _mapPicker(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String?;
    if (bind == null || bind.isEmpty) return const SizedBox.shrink();
    final normalizedBind = StateResolver.normalizeBind(bind);
    final height = _optDouble(node['height']) ?? 280;
    final style = (node['style'] as String?) ?? 'osm-bright';

    // Current picked value (survives rebuilds via the bound $local key).
    final cur = StateResolver.resolve(normalizedBind, state);
    final curLat = cur is Map ? _optDouble(cur['lat']) : null;
    final curLon = cur is Map ? _optDouble(cur['lon']) : null;
    final picked = (curLat != null && curLon != null)
        ? LatLng(curLat, curLon)
        : null;

    final meLat = _optDouble(
      StateResolver.resolve(r'$local.__device_lat__', state),
    );
    final meLng = _optDouble(
      StateResolver.resolve(r'$local.__device_lon__', state),
    );
    final me = (meLat != null && meLng != null) ? LatLng(meLat, meLng) : null;

    final markers = <Marker>[
      if (picked != null)
        Marker(
          point: picked,
          width: 40,
          height: 40,
          alignment: Alignment.topCenter,
          child: Icon(Icons.place, size: 34, color: tok.accentInk),
        ),
    ];

    return _finiteWidth(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _MapView(
            height: height,
            tileUrl: '${Config.tilesBase}/$style/{z}/{x}/{y}.png',
            markers: markers,
            me: me,
            meColor: tok.accent,
            accent: tok.accent,
            surface: tok.surface,
            textColor: tok.textStrong,
            radius: tok.brFor('card'),
            points: [if (picked != null) picked],
            directionsTarget: null,
            droppedNote: null,
            onTapPoint: (p) {
              onAction?.call('__input_update__', {
                'bind': normalizedBind,
                'value': {
                  'lat': double.parse(p.latitude.toStringAsFixed(6)),
                  'lon': double.parse(p.longitude.toStringAsFixed(6)),
                },
              });
            },
          ),
          SizedBox(height: tok.space('xtight')),
          Text(
            picked == null
                ? 'Tap the map to set a location'
                : '${picked.latitude.toStringAsFixed(4)}, ${picked.longitude.toStringAsFixed(4)}',
            style: tok.bodyStyle('xs', color: tok.textMuted),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  // Kanban: drag-and-drop board. data_source -> records; group_key names the
  // field holding each record's column value; columns -> [{value,label}]; card
  // is the template rendered per record; on drop, action_id fires with payload
  // {"id": <record id>, "to": <column value>}. Dragging is ephemeral; only the
  // drop (a real state change) dispatches an action — the principle in action.
  Widget _kanban(BuildContext context) {
    final tok = t(context);
    final data = _shapeRows(
        StateResolver.resolveList(node['data_source'], state),
    ).whereType<Map>().toList();
    final groupKey = node['group_key'] as String? ?? 'status';
    final columns = (node['columns'] as List?)?.whereType<Map>().toList() ?? [];
    final template = node['template'];
    final actionId = node['action_id'] as String?;
    if (template is! Map || columns.isEmpty) return const SizedBox.shrink();

    Widget card(Map record) {
      final rowState = Map<String, dynamic>.from(state);
      final rv = Map<String, dynamic>.from(record);
      rowState['\$item'] = rv;
      rowState['\$card'] = rv;
      return Padding(
        padding: EdgeInsets.only(bottom: tok.space('snug')),
        child: _RenderNode(
          node: Map<String, dynamic>.from(template),
          state: rowState,
          onAction: onAction,
          onPickFile: onPickFile,
          onUploadAudio: onUploadAudio,
          onUploadVideo: onUploadVideo,
          onImportCsv: onImportCsv,
          onListMembers: onListMembers,
          onPlaceSearch: onPlaceSearch,
          ephemeral: ephemeral,
          path: '$path/kanban/${record['id']}',
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final col in columns)
            Builder(
              builder: (context) {
                final colVal = col['value']?.toString() ?? '';
                final items = data
                    .where((r) => '${r[groupKey]}' == colVal)
                    .toList();
                return DragTarget<String>(
                  onWillAccept: (_) => true,
                  onAccept: (data) {
                    if (actionId != null) {
                      onAction?.call(actionId, {'id': data, 'to': colVal});
                    }
                  },
                  builder: (context, candidate, rejected) {
                    return Container(
                      width: 260,
                      margin: EdgeInsets.only(right: tok.space('normal')),
                      padding: tok.pad('snug'),
                      decoration: BoxDecoration(
                        color: candidate.isNotEmpty
                            ? tok.accentSoft
                            : tok.surfaceAlt,
                        borderRadius: tok.brFor('card'),
                        border: Border.all(color: tok.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Padding(
                            padding: EdgeInsets.only(bottom: tok.space('snug')),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  StateResolver.resolveString(
                                    col['label'],
                                    state,
                                  ),
                                  style: tok.headingStyle(
                                    'overline',
                                    color: tok.textMuted,
                                  ),
                                ),
                                Text(
                                  '${items.length}',
                                  style: tok.bodyStyle(
                                    'sm',
                                    color: tok.textFaint,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          for (final r in items)
                            Draggable<String>(
                              data: '${r['id']}',
                              // The drag feedback mounts in the app's root
                              // Overlay, OUTSIDE the miniapp subtree — so the
                              // tokens InheritedWidget isn't an ancestor there
                              // and any token read inside card(r) asserts
                              // ("TokenScope.of() called with no TokenScope
                              // ancestor"). Re-provide the scope explicitly.
                              feedback: TokenScope(
                                tokens: tok,
                                child: Material(
                                  color: Colors.transparent,
                                  child: SizedBox(width: 244, child: card(r)),
                                ),
                              ),
                              childWhenDragging: Opacity(
                                opacity: 0.4,
                                child: card(r),
                              ),
                              child: card(r),
                            ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
        ],
      ),
    );
  }
}
