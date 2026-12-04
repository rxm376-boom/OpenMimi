part of '../ast_renderer.dart';

// Form, collection form, tag input, range slider, tree, heatmap, pagination, banner, date range, code block.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

extension _FormBuilders on _RenderNode {

  // ==========================================================================
  // FORM — field-definition-driven inputs with required validation, inline
  // errors, submit-gating and reset. "fields" is a list of
  // {key, label, type, required?, options?, placeholder?}. On a valid submit it
  // fires action_id with the collected {key: value} map. Values are ephemeral
  // (form-local) until submit.
  // ==========================================================================
  String _fkey(Map f) => _firstField(f, ['key', 'name', 'id']);
  String _ftype(Map f) => _firstField(f, ['type']).toLowerCase();

  // ==========================================================================
  // COLLECTIONFORM — the enterprise CRUD atom. One node that renders a validated
  // form and, on submit, appends/updates a COLLECTION record. It OWNS a per-field
  // draft internally (auto-keyed off the node path), so there is no hand-wired
  // $local key to typo — the "form does nothing because the draft key mismatched"
  // bug is impossible by construction. Fields are fully author-defined:
  //   "fields":[{"key":"amount","label":"Amount","type":"number","required":true,
  //              "min":0},
  //             {"key":"category","label":"Category","type":"select",
  //              "options":[...] | "options_source":"$state.categories"}, ...]
  // Field "type" maps to a real input (text|email|number|textarea|select|
  // reference|toggle|checkbox|date|place) so ALL input types, options_source (incl.
  // relational pickers), and inline validation come for free. On submit it fires
  // "submit_action" with the assembled record as the payload — the app declares a
  // one-line {type:collection_insert, collection, value_source:"$action_payload"}
  // (or collection_update for edit). Cross-platform; validates before it fires.
  // ==========================================================================
  Widget _collectionForm(BuildContext context) {
    final tok = t(context);
    final fields = StateResolver.resolveList(
      node['fields'],
      state,
    ).whereType<Map>().where((f) => f['key'] != null).toList();
    if (fields.isEmpty) return const SizedBox.shrink();

    final submitAction = node['submit_action'] as String?;
    final title = StateResolver.resolveString(node['title'], state);
    final submitLabel = StateResolver.resolveString(
      node['submit_label'],
      state,
    );
    final resetOnSubmit = node['reset_on_submit'] != false;

    // The node `path` carries "/", "[", "]" (e.g. "/CollectionForm[1]"), which
    // are illegal in a StateResolver path. Unsanitized, "$local.__cf_/Collection
    // Form[1]_title" fails _barePath, falls to inline interpolation, resolves
    // "$local.__cf_" to "" and LEAKS the trailing "/CollectionForm[1]_title" into
    // the field. Collapse the dynamic key to word-chars so the bind is a clean
    // bare $local path that reads/writes the real draft value.
    String draftBind(Map f) {
      final key = '${path}_${f['key']}'.replaceAll(
        RegExp(r'[^A-Za-z0-9_]'),
        '_',
      );
      return '\$local.__cf_$key';
    }

    String fieldValue(Map f) =>
        StateResolver.resolveString(draftBind(f), state);

    // EDIT MODE: a bound "record" prefills the form. Seed each field's draft from
    // it ONCE per record (keyed on the record id), scheduled post-frame so we
    // never write $local during build. After the seed, the user's edits persist;
    // pointing the form at a DIFFERENT record (new id) re-seeds automatically.
    final rec = StateResolver.resolve(node['record'], state);
    final editing = rec is Map && rec['id'] != null;
    if (editing) {
      final seedKey = '$path#cfseed#${rec['id']}';
      if (!ephemeral.get<bool>(seedKey, false)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (ephemeral.get<bool>(seedKey, false)) return; // another build won
          ephemeral.set(seedKey, true);
          for (final f in fields) {
            final v = rec[f['key'].toString()];
            _emitInput(
              StateResolver.normalizeBind(draftBind(f)),
              v == null ? '' : '$v',
            );
          }
        });
      }
    }

    // Synthesize a real input node per field, bound to the auto draft, reusing
    // every input renderer + its inline validation. Nothing bespoke per type.
    Widget renderField(Map f, int i) {
      final child = <String, dynamic>{
        'type': _cfInputType(_cfType(f)),
        'bind': draftBind(f),
        // A "datetime" field IS the DatePicker in its date+time mode; the
        // author declares the type and the platform picks the mode, the same
        // way a "photo" field becomes a FileInput without being told how.
        if (_cfType(f) == 'datetime') 'mode': 'datetime',
      };
      // 'label' is intentionally NOT forwarded to the input: the text/number
      // input renderer ignores a `label` prop entirely (it is placeholder-driven)
      // and _select uses it for nothing, so a form field's caption never showed.
      // Render it ONCE here as a persistent caption above the input, uniformly
      // for every field type.
      for (final k in const [
        'placeholder',
        'required',
        'min',
        'max',
        'step',
        'min_length',
        'max_length',
        'pattern',
        'email',
        'rows',
        'options',
        // Model-emitted aliases for options — _resolveOptions accepts them,
        // so the synthesized input must carry them through.
        'choices',
        'items',
        'options_source',
        // DatePicker's mode ("date" | "time" | "datetime"); a datetime field
        // gets it below without the author writing one.
        'mode',
        'minute_interval',
        'option_label',
        'option_value',
        'error_message',
        'tone',
      ]) {
        if (f[k] != null) child[k] = f[k];
      }
      if (_cfType(f) == 'email') child['email'] = true;
      final cft = _cfType(f);
      if (cft == 'photo' || cft == 'image' || cft == 'file') {
        // Default the picker to images for photo/image fields; the FileInput's
        // button caption comes from upload_label (the field label still renders
        // as the caption above, like every other field).
        child['accept'] = f['accept'] ?? (cft == 'file' ? 'any' : 'image');
        if (f['upload_label'] != null) child['label'] = f['upload_label'];
      }
      final input = _child(context, child, i);

      final label = StateResolver.resolveString(f['label'], state);
      if (label.isEmpty) return input;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('tight')),
            child: Text(
              f['required'] == true ? '$label *' : label,
              style: tok.bodyStyle('sm').copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          input,
        ],
      );
    }

    final valid =
        submitAction != null &&
        fields.every((f) => _cfFieldError(f, fieldValue(f)) == null);

    void submit() {
      if (!valid) return;
      // ONE TAP, ONE RECORD. F75 (Journey 63): a double-click on "Save run"
      // logged the same five miles twice – both clicks ran this closure with
      // the drafts it had already captured. A second submit of this form
      // within a moment of the first is the same intent and goes nowhere;
      // a run logged deliberately later is a new one.
      final now = DateTime.now().millisecondsSinceEpoch;
      final sentKey = '$path#sentAt';
      if (now - ephemeral.get<int>(sentKey, 0) < 1500) return;
      ephemeral.set(sentKey, now);
      final record = <String, dynamic>{};
      for (final f in fields) {
        record[f['key'].toString()] = _cfTypedValue(f, fieldValue(f));
      }
      // Edit mode: carry the bound record's id so a collection_update matches it.
      if (editing) record['id'] = rec['id'];
      onAction?.call(submitAction, record);
      // Clear the drafts after an ADD; on EDIT keep the values — the record is
      // what it is, and blanking a form the user is still looking at reads as a
      // bug.
      if (resetOnSubmit && !editing) {
        for (final f in fields) {
          _emitInput(StateResolver.normalizeBind(draftBind(f)), '');
        }
        // ...and reset the fields' interaction state with them. Clearing the
        // drafts alone left every `#touched` flag set, so the freshly-blanked
        // required fields immediately painted "Required" — a form that looked
        // broken the instant it succeeded.
        ephemeral.clearPrefix('$path/');
      }
      // A CollectionForm inside a Modal dismisses it on submit, matching what
      // _form already does. Sheet-presented screens are handled a layer up, in
      // BuildChannelService.dispatchAction.
      final modalKey = _ModalScope.openKeyOf(context);
      if (modalKey != null) ephemeral.set(modalKey, false);
    }

    final kids = <Widget>[
      if (title.isNotEmpty) ...[
        _partTitle(context, 'title', title, tok.headingStyle('h4')) ?? Text(title, style: tok.headingStyle('h4')),
        SizedBox(height: tok.space('snug')),
      ],
      for (var i = 0; i < fields.length; i++) ...[
        renderField(fields[i], i),
        SizedBox(height: tok.space('snug')),
      ],
      // Full-width submit; greyed + inert until every field is valid.
      _Pressable(
        ephemeral: ephemeral,
        pathKey: '$path#cfsubmit',
        onTap: valid ? submit : null,
        builder: (_, __) => Opacity(
          opacity: valid ? 1.0 : 0.45,
          child: Container(
            width: double.infinity,
            alignment: Alignment.center,
            padding: EdgeInsets.symmetric(vertical: tok.space('snug')),
            decoration: BoxDecoration(
              color: tok.accent,
              borderRadius: tok.brFor('control'),
            ),
            child: Text(
              submitLabel.isEmpty ? 'Save' : submitLabel,
              style: tok.bodyStyle(
                'md',
                color: tok.onAccent,
                weight: 'semibold',
              ),
            ),
          ),
        ),
      ),
      // EDIT MODE: an optional delete. A synthesized danger Button so it reuses
      // the existing confirm-guard (no instant, unrecoverable deletes). The app
      // declares delete_action as a one-line collection_delete.
      if (editing && _cfDeleteAction() != null) ...[
        SizedBox(height: tok.space('snug')),
        _child(context, {
          'type': 'Button',
          'label': _cfDeleteLabel(),
          'action_id': _cfDeleteAction(),
          'action_payload': rec['id'],
          'variant': 'danger',
          'full_width': true,
          'confirm': {
            'title': 'Delete this?',
            'message': "This can't be undone.",
            'confirm_label': 'Delete',
            'cancel_label': 'Cancel',
            'tone': 'danger',
          },
        }, fields.length + 1),
      ],
    ];

    return Container(
      padding: tok.pad('relaxed'),
      decoration: Variants.cardDecoration(tok, 'elevated', null),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: kids,
      ),
    );
  }

  String _cfType(Map f) => (f['type'] ?? 'text').toString().toLowerCase();

  String? _cfDeleteAction() {
    final a = node['delete_action'];
    return (a is String && a.isNotEmpty) ? a : null;
  }

  String _cfDeleteLabel() {
    final l = StateResolver.resolveString(node['delete_label'], state);
    return l.isEmpty ? 'Delete' : l;
  }

  // Field type → real input component. "reference" is a relational picker: a
  // Select whose options_source points at another collection (stores the id,
  // shows the label). "email" is a TextInput with email validation armed.
  // "photo"/"image"/"file" synthesize a FileInput: the host uploads the pick
  // and the field's value is the hosted URL string — durable in the submitted
  // record like any other field, thumbnail-previewed while drafting.
  String _cfInputType(String type) {
    switch (type) {
      case 'photo':
      case 'image':
      case 'file':
        return 'FileInput';
      case 'number':
        return 'NumberInput';
      case 'stepper':
        return 'Stepper';
      case 'textarea':
        return 'TextArea';
      case 'select':
      case 'reference':
        return 'Select';
      case 'multiselect':
      case 'multi_select':
        return 'MultiSelect';
      case 'toggle':
      case 'boolean':
        return 'Toggle';
      case 'checkbox':
        return 'Checkbox';
      case 'date':
      // A SCHEDULE ROW NEEDS ONE DATETIME, and until this no form family could
      // fill one: the schema inference already types a *_at field "datetime"
      // while the form table stopped at "date", so "add a stop to the plan" —
      // the commonest runtime write on an event page — dropped out of the CRUD
      // macro and back to a hand-wired $local + action. Same component, its own
      // documented mode, which writes a full ISO date+time.
      case 'datetime':
        return 'DatePicker';
      default:
        return 'TextInput';
    }
  }

  // A field whose value is a LIST (a MultiSelect) rather than a scalar string —
  // read/written/validated as a list, not coerced through a string.
  bool _cfIsMulti(Map f) {
    final t = _cfType(f);
    return t == 'multiselect' || t == 'multi_select';
  }

  // Coerce a draft string to the record's typed value.
  dynamic _cfTypedValue(Map f, String v) {
    switch (_cfType(f)) {
      case 'number':
      case 'stepper':
        final n = double.tryParse(v.trim());
        if (n == null) return null;
        return n == n.roundToDouble() ? n.toInt() : n;
      case 'toggle':
      case 'boolean':
      case 'checkbox':
        return v == 'true';
      default:
        return v;
    }
  }

  // Submit-gate validity for one field (mirrors the inputs' inline rules; the
  // inputs still SHOW the detailed error — this just decides if submit is live).
  String? _cfFieldError(Map f, String value) {
    final v = value.trim();
    if (v.isEmpty) return f['required'] == true ? 'Required' : null;
    final minLen = _optInt(f['min_length']);
    if (minLen != null && v.length < minLen) return 'Too short';
    final maxLen = _optInt(f['max_length']);
    if (maxLen != null && v.length > maxLen) return 'Too long';
    if (f['email'] == true &&
        !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(v)) {
      return 'Invalid email';
    }
    final pattern = f['pattern'];
    if (pattern is String && pattern.isNotEmpty) {
      try {
        if (!RegExp(pattern).hasMatch(v)) return 'Invalid';
      } catch (_) {}
    }
    final minN = _optDouble(f['min']);
    final maxN = _optDouble(f['max']);
    if (minN != null || maxN != null) {
      final n = double.tryParse(v);
      if (n != null) {
        if (minN != null && n < minN) return 'Too small';
        if (maxN != null && n > maxN) return 'Too large';
      }
    }
    return null;
  }

  // ContactCapture: the "your details" card a visitor otherwise retypes on every
  // order. Each field binds to a $local key the order action reads; a signed-in
  // viewer's fields PRE-SEED from their platform identity ($context.caller_name /
  // caller_email / …) so members never retype what the platform already knows, and
  // the values persist per-device through the session so a repeat order is one tap.
  // (Cross-session anonymous persistence would need a server visitor profile; this
  // covers the member pre-fill + same-session reuse with zero new state to wire.)
  //   {"type":"ContactCapture","title":"Your details","fields":[
  //     {"bind":"$local.cust_name","label":"Name","from":"caller_name","required":true},
  //     {"bind":"$local.cust_phone","label":"Phone","type":"tel"}]}
  Widget _contactCapture(BuildContext context) {
    final tok = t(context);
    final fields = StateResolver.resolveList(node['fields'], state)
        .whereType<Map>()
        .where((f) => f['bind'] != null)
        .toList();
    if (fields.isEmpty) return const SizedBox.shrink();
    final title = StateResolver.resolveString(node['title'], state);

    // Pre-seed each field ONCE from the signed-in identity when its bind is still
    // empty. "from" is a $context field name (caller_name / caller_email / …) or a
    // full "$…" path. Scheduled post-frame so we never write $local during build.
    for (final f in fields) {
      final fromRaw = f['from'] ?? f['from_context'] ?? f['from_profile'];
      if (fromRaw is! String || fromRaw.isEmpty) continue;
      final bind = f['bind'] as String;
      if (StateResolver.resolveString(bind, state).isNotEmpty) continue;
      final src = fromRaw.startsWith('\$') ? fromRaw : '\$context.$fromRaw';
      final ctxVal = StateResolver.resolveString(src, state);
      if (ctxVal.isEmpty) continue;
      // "Guest" is the platform's word for somebody who gave no name – not a
      // name to put on an order (owner, Oct 12 2026: a shop holds stock only
      // for a real name and an email).
      if (src == r'$context.caller_name' && ctxVal.trim().toLowerCase() == 'guest') continue;
      final seedKey = '$path#cc#$bind';
      if (ephemeral.get<bool>(seedKey, false)) continue;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (ephemeral.get<bool>(seedKey, false)) return;
        ephemeral.set(seedKey, true);
        _emitInput(StateResolver.normalizeBind(bind), ctxVal);
      });
    }

    Widget renderField(Map f, int i) {
      final child = <String, dynamic>{
        'type': _cfInputType(_cfType(f)),
        'bind': f['bind'],
      };
      for (final k in const [
        'placeholder',
        'required',
        'email',
        'pattern',
        'min_length',
        'max_length',
        'options',
        // Model-emitted aliases for options — _resolveOptions accepts them,
        // so the synthesized input must carry them through.
        'choices',
        'items',
        'options_source',
        // DatePicker's mode ("date" | "time" | "datetime"); a datetime field
        // gets it below without the author writing one.
        'mode',
        'minute_interval',
      ]) {
        if (f[k] != null) child[k] = f[k];
      }
      if (_cfType(f) == 'email') child['email'] = true;
      final cft = _cfType(f);
      if (cft == 'photo' || cft == 'image' || cft == 'file') {
        // Default the picker to images for photo/image fields; the FileInput's
        // button caption comes from upload_label (the field label still renders
        // as the caption above, like every other field).
        child['accept'] = f['accept'] ?? (cft == 'file' ? 'any' : 'image');
        if (f['upload_label'] != null) child['label'] = f['upload_label'];
      }
      final input = _child(context, child, i);
      final label = StateResolver.resolveString(f['label'], state);
      if (label.isEmpty) return input;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('tight')),
            child: Text(
              f['required'] == true ? '$label *' : label,
              style: tok.bodyStyle('sm').copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          input,
        ],
      );
    }

    final kids = <Widget>[
      if (title.isNotEmpty) ...[
        _partTitle(context, 'title', title, tok.headingStyle('h4')) ?? Text(title, style: tok.headingStyle('h4')),
        SizedBox(height: tok.space('snug')),
      ],
      for (var i = 0; i < fields.length; i++) ...[
        renderField(fields[i], i),
        if (i < fields.length - 1) SizedBox(height: tok.space('snug')),
      ],
    ];

    return Container(
      padding: tok.pad('relaxed'),
      decoration: Variants.cardDecoration(tok, 'elevated', null),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: kids,
      ),
    );
  }

  // FormCard: the batteries-included "add a row to a $state array" form — the
  // state-array twin of CollectionForm. Declares its fields once (each a `bind`
  // to an author-named $local draft), and on submit fires the whole typed field
  // map as the payload to a single action (an `array_add`, which owns id-gen,
  // attribution, clearing, toast and navigate). Collapses the hand-rolled
  // draft-inputs + array_push + per-field manual-clear + toast triad.
  //
  //   {"type":"FormCard","submit":"add_expense","submit_label":"Add",
  //    "fields":[{"bind":"$local.desc","label":"What","required":true},
  //              {"bind":"$local.amount","label":"How much","type":"number"}]}
  //   "add_expense":{"type":"array_add","target":"expenses",
  //                  "value_source":"$action_payload","attribute":true,
  //                  "toast":"Added 💸","then":"overview"}
  Widget _formCard(BuildContext context) {
    final tok = t(context);
    final fields = StateResolver.resolveList(node['fields'], state)
        .whereType<Map>()
        .where((f) => f['bind'] != null || f['key'] != null)
        .toList();
    if (fields.isEmpty) return const SizedBox.shrink();

    final submitAction =
        (node['submit'] ?? node['submit_action'] ?? node['action_id'])
            as String?;
    final title = StateResolver.resolveString(node['title'], state);
    final submitLabel = StateResolver.resolveString(node['submit_label'], state);
    final resetOnSubmit = node['reset_on_submit'] != false;

    // A field's draft bind: an explicit `bind`, else derive one from `key`.
    // Bare names (no $-namespace) resolve to null, so default them to $local.
    String draftBind(Map f) {
      final raw = (f['bind'] ?? '\$local.${f['key']}').toString();
      return raw.startsWith('\$') ? raw : '\$local.$raw';
    }

    // The payload key this field writes into the row: explicit `key`, else the
    // last path segment of the bind (e.g. "$local.amount" -> "amount").
    String payloadKey(Map f) {
      if (f['key'] != null) return f['key'].toString();
      final b = draftBind(f);
      final seg = b.split('.').last;
      return seg.isEmpty ? b : seg;
    }

    String fieldValue(Map f) =>
        StateResolver.resolveString(draftBind(f), state);

    Widget renderField(Map f, int i) {
      final child = <String, dynamic>{
        'type': _cfInputType(_cfType(f)),
        'bind': draftBind(f),
        // A "datetime" field IS the DatePicker in its date+time mode; the
        // author declares the type and the platform picks the mode, the same
        // way a "photo" field becomes a FileInput without being told how.
        if (_cfType(f) == 'datetime') 'mode': 'datetime',
      };
      for (final k in const [
        'placeholder',
        'required',
        'min',
        'max',
        'step',
        'min_length',
        'max_length',
        'pattern',
        'email',
        'rows',
        'options',
        // Model-emitted aliases for options — _resolveOptions accepts them,
        // so the synthesized input must carry them through.
        'choices',
        'items',
        'options_source',
        // DatePicker's mode ("date" | "time" | "datetime"); a datetime field
        // gets it below without the author writing one.
        'mode',
        'minute_interval',
        'option_label',
        'option_value',
        'error_message',
        'tone',
      ]) {
        if (f[k] != null) child[k] = f[k];
      }
      if (_cfType(f) == 'email') child['email'] = true;
      final cft = _cfType(f);
      if (cft == 'photo' || cft == 'image' || cft == 'file') {
        // Default the picker to images for photo/image fields; the FileInput's
        // button caption comes from upload_label (the field label still renders
        // as the caption above, like every other field).
        child['accept'] = f['accept'] ?? (cft == 'file' ? 'any' : 'image');
        if (f['upload_label'] != null) child['label'] = f['upload_label'];
      }
      final input = _child(context, child, i);

      final label = StateResolver.resolveString(f['label'], state);
      if (label.isEmpty) return input;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('tight')),
            child: Text(
              f['required'] == true ? '$label *' : label,
              style: tok.bodyStyle('sm').copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          input,
        ],
      );
    }

    // A MultiSelect field's raw value: the bound list (never a stringified one).
    List<dynamic> multiValue(Map f) {
      final v = StateResolver.resolve(draftBind(f), state);
      return v is List ? v : const <dynamic>[];
    }

    final valid = submitAction != null &&
        fields.every((f) {
          if (_cfIsMulti(f)) {
            return f['required'] != true || multiValue(f).isNotEmpty;
          }
          return _cfFieldError(f, fieldValue(f)) == null;
        });

    void submit() {
      if (!valid) return;
      // ONE TAP, ONE RECORD. F75 (Journey 63): a double-click on "Save run"
      // logged the same five miles twice – both clicks ran this closure with
      // the drafts it had already captured. A second submit of this form
      // within a moment of the first is the same intent and goes nowhere;
      // a run logged deliberately later is a new one.
      final now = DateTime.now().millisecondsSinceEpoch;
      final sentKey = '$path#sentAt';
      if (now - ephemeral.get<int>(sentKey, 0) < 1500) return;
      ephemeral.set(sentKey, now);
      final record = <String, dynamic>{};
      for (final f in fields) {
        record[payloadKey(f)] =
            _cfIsMulti(f) ? multiValue(f) : _cfTypedValue(f, fieldValue(f));
      }
      onAction?.call(submitAction!, record);
      // Clear the drafts locally for instant feedback. array_add also clears
      // its declared clear_bind server-side; this keeps the visible inputs in
      // sync without waiting for the round-trip. A list field clears to [].
      if (resetOnSubmit) {
        for (final f in fields) {
          _emitInput(
            StateResolver.normalizeBind(draftBind(f)),
            _cfIsMulti(f) ? const <dynamic>[] : '',
          );
        }
        // Same hole as CollectionForm: without this the fields stay `#touched`
        // after the reset and every required one paints "Required" on an empty
        // form the user just submitted successfully.
        ephemeral.clearPrefix('$path/');
      }
    }

    final kids = <Widget>[
      if (title.isNotEmpty) ...[
        _partTitle(context, 'title', title, tok.headingStyle('h4')) ?? Text(title, style: tok.headingStyle('h4')),
        SizedBox(height: tok.space('snug')),
      ],
      for (var i = 0; i < fields.length; i++) ...[
        renderField(fields[i], i),
        SizedBox(height: tok.space('snug')),
      ],
      _Pressable(
        ephemeral: ephemeral,
        pathKey: '$path#fcsubmit',
        onTap: valid ? submit : null,
        builder: (_, __) => Opacity(
          opacity: valid ? 1.0 : 0.45,
          child: Container(
            width: double.infinity,
            alignment: Alignment.center,
            padding: EdgeInsets.symmetric(vertical: tok.space('snug')),
            decoration: BoxDecoration(
              color: tok.accent,
              borderRadius: tok.brFor('control'),
            ),
            child: Text(
              submitLabel.isEmpty ? 'Add' : submitLabel,
              style: tok.bodyStyle('md', color: tok.onAccent, weight: 'semibold'),
            ),
          ),
        ),
      ),
    ];

    return Container(
      padding: tok.pad('relaxed'),
      decoration: Variants.cardDecoration(tok, 'elevated', null),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: kids,
      ),
    );
  }

  Widget _form(BuildContext context) {
    final tok = t(context);
    // A hoisted Modal overlay sits ABOVE the Navigator's route entries, so any
    // input that opens via a pushed route (a DropdownButton menu, or
    // showDatePicker's dialog) renders BEHIND the modal card+scrim and looks
    // dead. Detect the modal context so select/date fields fall back to an
    // inline, route-free picker that lives in the modal's own scroll view.
    final inModal =
        context.getElementForInheritedWidgetOfExactType<_ModalScope>() != null;
    final fields = StateResolver.resolveList(
      node['fields'],
      state,
    ).whereType<Map>().toList();
    if (fields.isEmpty) return const SizedBox.shrink();
    final actionId = node['action_id'] as String?;
    final submitLabel = StateResolver.resolveString(
      node['submit_label'],
      state,
    );
    final editingSubmitLabel =
        EditScope.of(context) &&
        _hostViewer(state) &&
        _stateOwnerKey(node['submit_label']) != null;
    final ver = ephemeral.get<int>('$path#ver', 0);
    final errs = ephemeral.get<Map>('$path#errs', const {});

    // "values" prefills the form from a record — this is what lets ONE Form
    // serve both add (no values) and edit (a record). Field state is scoped by
    // the record id so switching records re-seeds cleanly instead of leaking
    // the previous record's edits.
    final valuesRaw = StateResolver.resolve(node['values'], state);
    final values = valuesRaw is Map ? valuesRaw : const {};
    final recordKey = (values['id'] ?? '').toString();

    final col = <Widget>[];
    for (final f in fields) {
      final key = _fkey(f);
      final label = _firstField(f, ['label', 'title']);
      final type = _ftype(f);
      final required = f['required'] == true;
      final placeholder = _firstField(f, ['placeholder', 'hint']);
      final vKey = '$path#v_${recordKey}_$key';
      // `values` (the edit-record prefill) wins; a declared bind is the fallback
      // so a field prefilled by set_local_fields opens with its value showing.
      final prefill = values[key] ?? StateResolver.resolve(f['bind'], state);
      // errs maps key -> message ("Required", "Must be ≥ 0", a pattern error…).
      // Legacy `true` values (pre-message builds) still render as "Required".
      final errMsg = errs[key] == true
          ? 'Required'
          : (errs[key] ?? '').toString();
      final err = errMsg.isNotEmpty;

      // Hidden fields (e.g. the record id carried into an edit's update action)
      // are prefilled and submitted, but never rendered.
      if (f['hidden'] == true) continue;

      if (label.isNotEmpty) {
        col.add(
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('xtight')),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: _maybeEditableText(
                    context,
                    display: label,
                    style: tok.bodyStyle('sm', weight: 'semibold'),
                    expr: f['label'] ?? f['title'],
                    slot: 'fields_${col.length}_label',
                  ),
                ),
                if (required)
                  Text(' *', style: tok.bodyStyle('sm', weight: 'semibold')),
              ],
            ),
          ),
        );
      }

      // BIND MIRRORING. A Form field is addressed by `key` and submitted in the
      // action payload, but the model also writes `bind` on fields — the syntax
      // every other input uses — and then has its action read $local.<draft>.
      // CollectionForm and FormCard both honour that; Form alone ignored it, so
      // the value went into the payload under `key`, $local was never written,
      // and an action whose value_source read $local.<draft> inserted nulls.
      // Writing BOTH keeps `key`-based submit working and makes `bind` mean what
      // it means everywhere else.
      final bindSpec = f['bind'];
      final String? fieldBind = (bindSpec is String && bindSpec.trim().isNotEmpty)
          ? StateResolver.normalizeBind(bindSpec)
          : null;

      void put(dynamic v) {
        ephemeral.set(vKey, v);
        if (fieldBind != null) _emitInput(fieldBind, v);
      }

      Widget input;
      if (type == 'toggle' || type == 'checkbox') {
        final on = ephemeral.get<bool>(vKey, prefill == true);
        input = Row(
          children: [
            Switch(value: on, onChanged: put),
            if (placeholder.isNotEmpty)
              Expanded(
                child: Text(
                  placeholder,
                  style: tok.bodyStyle('sm', color: tok.textMuted),
                ),
              ),
          ],
        );
      } else if (type == 'select') {
        // Same resolver as a standalone Select: options_source +
        // option_label/option_value, the choices/items aliases, scalar
        // entries and all_option. This path used to read `options` only, so
        // a field sourcing its choices from state opened an EMPTY dropdown.
        final opts = _optionsFor(f);
        final cur = ephemeral.get<String?>(vKey, prefill?.toString());
        if (inModal) {
          // Route-free inline dropdown: a tappable field that expands its
          // options in place (ephemeral open flag), so it works inside the
          // hoisted modal overlay where a DropdownButton menu would open hidden
          // behind the card.
          final openKey = '$path#selopen_${recordKey}_$key';
          final isOpen = ephemeral.get<bool>(openKey, false);
          Map? selected;
          for (final o in opts) {
            if ('${o['value'] ?? o['label']}' == cur) {
              selected = o;
              break;
            }
          }
          final selLabel = selected != null
              ? '${selected['label'] ?? selected['value']}'
              : (placeholder.isEmpty ? 'Select…' : placeholder);
          input = Column(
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
                    border: Border.all(
                      color: err ? tok.toneColor('danger') : tok.border,
                    ),
                    borderRadius: tok.brFor('control'),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          selLabel,
                          style: tok.bodyStyle(
                            'md',
                            color: selected != null
                                ? tok.textStrong
                                : tok.textMuted,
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
                      for (final o in opts)
                        InkWell(
                          onTap: () {
                            put('${o['value'] ?? o['label']}');
                            ephemeral.set(openKey, false);
                          },
                          child: Container(
                            width: double.infinity,
                            padding: EdgeInsets.symmetric(
                              horizontal: tok.space('snug'),
                              vertical: tok.space('snug'),
                            ),
                            child: Text(
                              '${o['label'] ?? o['value']}',
                              style: tok.bodyStyle(
                                'md',
                                color: ('${o['value'] ?? o['label']}' == cur)
                                    ? tok.accentInk
                                    : tok.textStrong,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (err)
                Padding(
                  padding: EdgeInsets.only(top: tok.space('xtight')),
                  child: Text(
                    errMsg,
                    style: tok.bodyStyle('sm', color: tok.toneInk('danger')),
                  ),
                ),
            ],
          );
        } else {
          input = DropdownButtonFormField<String>(
            value: opts.any((o) => '${o['value'] ?? o['label']}' == cur)
                ? cur
                : null,
            isExpanded: true,
            hint: Text(placeholder.isEmpty ? 'Select…' : placeholder),
            items: [
              for (final o in opts)
                DropdownMenuItem(
                  value: '${o['value'] ?? o['label']}',
                  child: Text('${o['label'] ?? o['value']}'),
                ),
            ],
            onChanged: put,
            decoration: InputDecoration(
              isDense: true,
              errorText: err ? errMsg : null,
              border: const OutlineInputBorder(),
            ),
          );
        }
      } else if (type == 'date') {
        // A date field is ALWAYS a calendar picker (never free-form text).
        // Stores a date-only ISO-8601 string (yyyy-MM-dd) into the field value.
        final cur = ephemeral.get<String?>(vKey, prefill?.toString());
        final parsed = (cur != null && cur.isNotEmpty)
            ? DateTime.tryParse(cur)
            : null;
        final shown = parsed != null
            ? Formatters.apply(cur!, 'date:long')
            : (placeholder.isEmpty ? 'Select a date' : placeholder);
        if (inModal) {
          // Route-free inline calendar: showDatePicker's dialog is pushed onto
          // the Navigator BELOW the modal overlay entry, so it opens hidden
          // behind the card. CalendarDatePicker renders inline (no route),
          // toggled open in place within the modal's scroll view.
          final now = DateTime.now();
          final first = DateTime(now.year - 10);
          final last = DateTime(now.year + 10);
          var initial = parsed ?? now;
          if (initial.isBefore(first)) initial = first;
          if (initial.isAfter(last)) initial = last;
          final openKey = '$path#dateopen_${recordKey}_$key';
          final isOpen = ephemeral.get<bool>(openKey, false);
          input = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton(
                onPressed: () => ephemeral.set(openKey, !isOpen),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                  alignment: Alignment.centerLeft,
                  foregroundColor: tok.textStrong,
                  side: BorderSide(
                    color: err ? tok.toneColor('danger') : tok.border,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: tok.brFor('control'),
                  ),
                  padding: EdgeInsets.symmetric(horizontal: tok.space('snug')),
                ),
                child: Row(
                  children: [
                    Icon(Icons.calendar_today, size: 16, color: tok.accentInk),
                    SizedBox(width: tok.space('snug')),
                    Expanded(
                      child: Text(
                        shown,
                        style: tok.bodyStyle(
                          'md',
                          color: parsed != null
                              ? tok.textStrong
                              : tok.textMuted,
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
              if (isOpen)
                Container(
                  margin: EdgeInsets.only(top: tok.space('xtight')),
                  decoration: BoxDecoration(
                    border: Border.all(color: tok.border),
                    borderRadius: tok.brFor('control'),
                    color: tok.surface,
                  ),
                  child: CalendarDatePicker(
                    initialDate: initial,
                    firstDate: first,
                    lastDate: last,
                    onDateChanged: (picked) {
                      ephemeral.set(
                        vKey,
                        picked.toIso8601String().split('T').first,
                      );
                      ephemeral.set(openKey, false);
                    },
                  ),
                ),
            ],
          );
        } else {
          input = OutlinedButton(
            onPressed: () async {
              final now = DateTime.now();
              final picked = await showDatePicker(
                context: context,
                useRootNavigator: _ModalScope.useRootNavigator(context),
                initialDate: parsed ?? now,
                firstDate: DateTime(now.year - 10),
                lastDate: DateTime(now.year + 10),
              );
              if (picked != null) {
                put(picked.toIso8601String().split('T').first);
              }
            },
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(46),
              alignment: Alignment.centerLeft,
              foregroundColor: tok.textStrong,
              side: BorderSide(
                color: err ? tok.toneColor('danger') : tok.border,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: tok.brFor('control'),
              ),
              padding: EdgeInsets.symmetric(horizontal: tok.space('snug')),
            ),
            child: Row(
              children: [
                Icon(Icons.calendar_today, size: 16, color: tok.accentInk),
                SizedBox(width: tok.space('snug')),
                Expanded(
                  child: Text(
                    shown,
                    style: tok.bodyStyle(
                      'md',
                      color: parsed != null ? tok.textStrong : tok.textMuted,
                    ),
                  ),
                ),
              ],
            ),
          );
        }
      } else if (type == 'place') {
        // A REAL place, not a typed string. Type-ahead over the geocoder; the
        // pick carries coordinates, so a form that captures an address can
        // produce a mappable record instead of prose nobody can plot.
        //
        // Coordinates land in SIBLING fields (default "<key>_lat"/"<key>_lon",
        // renameable via lat_field/lon_field) because the submit collector
        // gathers the payload by walking declared fields -- writing a key no
        // field declares would drop it silently. Declare them hidden:true and
        // they are prefilled and submitted without ever rendering.
        //
        // Renders inline, so unlike a date or select field it needs no
        // in-modal special case: there is no route to land behind the card.
        final cur = (ephemeral.get<dynamic>(vKey, prefill) ?? '').toString();
        final latField = (f['lat_field'] ?? '${key}_lat').toString();
        final lonField = (f['lon_field'] ?? '${key}_lon').toString();

        if (onPlaceSearch == null) {
          // No host lookup (preview/export): a plain text field still lets them
          // type an address. Better a string than a dead control.
          input = TextFormField(
            initialValue: cur,
            onChanged: put,
            style: tok.bodyStyle('md'),
            decoration: InputDecoration(
              hintText: placeholder.isEmpty ? 'Address or place' : placeholder,
              isDense: true,
              errorText: err ? errMsg : null,
              border: const OutlineInputBorder(),
            ),
          );
        } else {
          input = _PlaceInputField(
            tok: tok,
            ephemeral: ephemeral,
            pathKey: '$path#place_${recordKey}_$key',
            current: cur,
            placeholder: placeholder.isEmpty
                ? 'Search a place or address…'
                : placeholder,
            search: onPlaceSearch!,
            onPick: (p) {
              put((p['formatted'] ?? p['name'] ?? '').toString());
              ephemeral.set('$path#v_${recordKey}_$latField', p['lat']);
              ephemeral.set('$path#v_${recordKey}_$lonField', p['lon']);
            },
          );
        }
      } else if (type == 'photo' || type == 'image' || type == 'file') {
        // Upload field: tap → the host picks & uploads → the hosted URL string
        // becomes the field value, submitted in the payload like any other
        // field. Image accepts show a thumbnail so the attachment reads as
        // "attached", not just a checkmark (mirrors the standalone FileInput).
        final cur = (ephemeral.get<dynamic>(vKey, prefill) ?? '').toString();
        final accept =
            (f['accept'] ?? (type == 'file' ? 'any' : 'image')).toString();
        final upKey = '$vKey#uploading';
        final uploading = ephemeral.get<bool>(upKey, false);
        final hasFile = cur.isNotEmpty;
        final isImage = accept.contains('image');
        Future<void> pickAndPut() async {
          if (onPickFile == null) return;
          ephemeral.set(upKey, true);
          try {
            final url = await onPickFile!(accept);
            if (url != null && url.isNotEmpty) put(url);
          } finally {
            ephemeral.set(upKey, false);
          }
        }

        final btn = OutlinedButton.icon(
          onPressed: (uploading || onPickFile == null) ? null : pickAndPut,
          icon: uploading
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  hasFile
                      ? Icons.check_circle
                      : (isImage
                            ? Icons.add_a_photo_outlined
                            : Icons.upload_file),
                  size: 18,
                  color: hasFile ? tok.toneInk('success') : null,
                ),
          label: Text(
            uploading
                ? 'Uploading…'
                : hasFile
                ? (isImage ? 'Replace photo' : 'Replace file')
                : (placeholder.isEmpty
                      ? (isImage ? 'Add photo' : 'Upload file')
                      : placeholder),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          style: err
              ? OutlinedButton.styleFrom(
                  side: BorderSide(color: tok.toneColor('danger')),
                )
              : null,
        );
        input = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasFile && isImage) ...[
              ClipRRect(
                borderRadius: tok.brFor('card'),
                child: Image.network(
                  cur,
                  height: 120,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(
                    height: 120,
                    width: 160,
                    color: tok.surfaceInset,
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.broken_image_outlined,
                      color: tok.textFaint,
                    ),
                  ),
                ),
              ),
              SizedBox(height: tok.space('tight')),
            ],
            btn,
            if (err)
              Padding(
                padding: EdgeInsets.only(top: tok.space('xtight')),
                child: Text(
                  errMsg,
                  style: tok.bodyStyle('sm', color: tok.toneInk('danger')),
                ),
              ),
          ],
        );
      } else {
        final isNum = type == 'number';
        final lines = type == 'textarea' ? 4 : 1;
        input = TextFormField(
          key: ValueKey('$vKey#$ver'),
          initialValue: prefill?.toString() ?? '',
          keyboardType: isNum ? TextInputType.number : null,
          maxLines: lines,
          onChanged: put,
          decoration: InputDecoration(
            isDense: true,
            hintText: placeholder.isEmpty ? null : placeholder,
            errorText: err ? errMsg : null,
            border: const OutlineInputBorder(),
          ),
        );
      }
      col.add(input);
      col.add(SizedBox(height: tok.space('snug')));
    }

    void submit() {
      final newErrs = <String, String>{};
      final payload = <String, dynamic>{};
      for (final f in fields) {
        final key = _fkey(f);
        final type = _ftype(f);
        final required = f['required'] == true;
        final vKey = '$path#v_${recordKey}_$key';
        final prefill = values[key];
        dynamic v;
        if (type == 'toggle' || type == 'checkbox') {
          v = ephemeral.get<bool>(vKey, prefill == true);
        } else {
          v = ephemeral.get<dynamic>(vKey, prefill ?? '');
        }
        payload[key] = v;
        final empty = v == null || (v is String && v.trim().isEmpty);
        if (required && empty) {
          newErrs[key] = 'Required';
          continue;
        }
        // DECLARATIVE VALIDATION — renderer-owned, per field:
        //   number fields: "min"/"max" bound the VALUE (and a non-numeric
        //     entry errors); a valid number is submitted as a typed num, so
        //     array_sum/Chart aggregates downstream stay correct.
        //   text fields: "min"/"max" bound the LENGTH; "pattern" is a regex
        //     with an optional custom "error" message.
        // Validation state is ephemeral; only the validated payload leaves.
        if (!empty && v is String) {
          final minV = f['min'];
          final maxV = f['max'];
          if (type == 'number') {
            final n = num.tryParse(v.trim());
            if (n == null) {
              newErrs[key] = 'Enter a number';
            } else if (minV is num && n < minV) {
              newErrs[key] = 'Must be at least $minV';
            } else if (maxV is num && n > maxV) {
              newErrs[key] = 'Must be at most $maxV';
            } else {
              payload[key] = n == n.roundToDouble() ? n.round() : n;
            }
          } else {
            final len = v.trim().length;
            if (minV is num && len < minV) {
              newErrs[key] = 'At least ${minV.toInt()} characters';
            } else if (maxV is num && len > maxV) {
              newErrs[key] = 'At most ${maxV.toInt()} characters';
            } else {
              final pat = f['pattern'];
              if (pat is String && pat.isNotEmpty) {
                try {
                  if (!RegExp(pat).hasMatch(v)) {
                    newErrs[key] = (f['error'] ?? 'Invalid format').toString();
                  }
                } catch (_) {
                  // A malformed regex from the model must never crash a form —
                  // skip the check rather than block every submit.
                }
              }
            }
          }
        }
      }
      if (newErrs.isNotEmpty) {
        ephemeral.set('$path#errs', newErrs);
        return;
      }
      ephemeral.set('$path#errs', const {});
      for (final f in fields) {
        final type = _ftype(f);
        ephemeral.set(
          '$path#v_${recordKey}_${_fkey(f)}',
          (type == 'toggle' || type == 'checkbox') ? false : null,
        );
      }
      ephemeral.set('$path#ver', ver + 1);
      if (actionId != null) onAction?.call(actionId, payload);
      // A Form inside a Modal dismisses it on a successful submit -- the
      // near-universal add/edit-dialog behaviour -- without the author wiring a
      // close_action. No-op for an inline form (openKey null). Closing also
      // stops the just-cleared fields from flashing their stale prefill.
      final modalKey = _ModalScope.openKeyOf(context);
      if (modalKey != null) ephemeral.set(modalKey, false);
    }

    col.add(SizedBox(height: tok.space('tight')));
    col.add(
      SizedBox(
        width: double.infinity,
        child: FilledButton(
          onPressed: editingSubmitLabel ? null : submit,
          style: FilledButton.styleFrom(
            backgroundColor: tok.accent,
            minimumSize: const Size.fromHeight(46),
          ),
          child: _maybeEditableText(
            context,
            display: submitLabel.isEmpty ? 'Submit' : submitLabel,
            style: tok
                .bodyStyle('md', weight: 'semibold')
                .copyWith(color: tok.onAccent),
            expr: node['submit_label'],
            slot: 'submit_label',
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: col,
    );
  }

  Widget _mediaFallback(
    DesignTokens tok,
    IconData icon,
    String label,
    String src,
  ) {
    return Container(
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.border),
      ),
      child: Row(
        children: [
          Icon(icon, size: 30, color: tok.accentInk),
          SizedBox(width: tok.space('snug')),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: tok.bodyStyle('md', weight: 'semibold')),
                Text(
                  src,
                  style: tok.bodyStyle('xs', color: tok.textMuted),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            icon: Icon(Icons.copy, size: 18, color: tok.textMuted),
            onPressed: () => Clipboard.setData(ClipboardData(text: src)),
          ),
        ],
      ),
    );
  }

  Widget _videoEmbed(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String?;
    final hasBind = bind != null && bind.isNotEmpty;
    final (readPath, writeKey) = hasBind ? _RenderNode._videoBindPaths(bind!) : ('', '');
    final url = hasBind
        ? StateResolver.resolveString(readPath, state)
        : StateResolver.resolveString(node['url'] ?? node['src'], state);
    final height = _optDouble(node['height']) ?? 220;

    final videoIsOwner = _hostViewer(state);
    // Same posture as AudioPlayer: a bound video slot is live page furniture
    // the owner curates during ordinary use — add AND replace work in normal
    // view mode (replace is pencil → pick/paste, with a cancel). Owner-gated
    // server-side via __owner_field_update__ regardless.
    final canEdit = hasBind && videoIsOwner && onAction != null;
    final canAdd = canEdit;
    final editKey = '$path#videoedit';
    final editing = ephemeral.get(editKey, false);
    final label = StateResolver.resolveString(
      node['placeholder'] ?? node['title'],
      state,
    );
    final poster = StateResolver.resolveString(node['poster'], state);

    // Visible caption UNDER the video — owner-authored page content, distinct
    // from `label`/`placeholder` (which only label the add/replace slot). Shown
    // whenever it has text, and always in owner Edit Mode (so a blank caption can
    // be added) when bound to an owner-writable $state.<key>.
    final caption = StateResolver.resolveString(node['caption'], state);
    final captionEditable =
        EditScope.of(context) &&
        _hostViewer(state) &&
        _stateOwnerKey(node['caption']) != null;

    Widget withCaption(Widget playerWidget) {
      if (caption.isEmpty && !captionEditable) return playerWidget;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          playerWidget,
          SizedBox(height: tok.space('tight')),
          _maybeEditableText(
            context,
            display: caption,
            style: tok.bodyStyle('sm', color: tok.textMuted),
            maxLines: 2,
            expr: node['caption'],
            slot: 'caption',
          ),
        ],
      );
    }

    // COMPACT BUTTON MODE — a small button that opens the video (or the owner's
    // add flow) in a dialog, instead of a full-width block.
    if (node['display'] == 'button') {
      return _videoButton(context, tok, bind, hasBind, url, canEdit, poster);
    }

    // Owner adding (empty slot) OR replacing (overlay pencil) → the
    // add/replace flow (upload a file OR paste a link), any mode. onExit is
    // set only when there's a current video to return to.
    if ((canAdd && url.isEmpty) || (canEdit && editing)) {
      return _VideoAddView(
        tok: tok,
        height: height,
        label: label.isEmpty
            ? (url.isEmpty ? 'Add the video' : 'Replace the video')
            : label,
        poster: poster,
        normalizedBind: writeKey,
        onUploadVideo: onUploadVideo,
        onAction: onAction,
        onExit: url.isEmpty ? null : () => ephemeral.set(editKey, false),
      );
    }

    if (url.isNotEmpty) {
      // EDIT MODE MOUNTS NO PLAYER. A video player is a DOM <iframe> on web and
      // a WebView on native; either way it takes pointer events from the
      // browser/platform directly, so anything Flutter paints above it — this
      // component's own "Change" pencil, and the host's edit and publish bars —
      // stops receiving taps and the click opens the video instead. Painting
      // order loses to the DOM. While the owner is arranging the page there is
      // nothing to gain from a live player, so show the designed slot instead
      // and give every control its taps back. (MediaCard solves the same
      // problem with click-to-play; a VideoEmbed outside edit mode keeps
      // playing inline as it always has.)
      if (EditScope.of(context)) {
        return withCaption(
          Stack(
            children: [
              _videoPlaceholder(
                tok,
                height,
                label.isEmpty ? 'Video' : label,
                poster,
              ),
              Positioned(
                top: 8,
                right: 8,
                child: Material(
                  color: Colors.black54,
                  shape: const CircleBorder(),
                  child: IconButton(
                    icon: const Icon(Icons.edit, size: 18, color: Colors.white),
                    tooltip: 'Change video',
                    onPressed: () => ephemeral.set(editKey, true),
                  ),
                ),
              ),
            ],
          ),
        );
      }

      final player = media_embed.videoInlineSupported
          ? ClipRRect(
              borderRadius: tok.brFor('card'),
              child: media_embed.buildVideoView(url, height),
            )
          : _mediaFallback(tok, Icons.play_circle, 'Video', url);
      if (!canEdit) return withCaption(player);
      // Owner, outside edit mode: a small "Change" control overlaid on the
      // player. Still an overlay-over-iframe, but this is the pre-existing
      // behaviour and the consequential surfaces (publish/edit chrome) are
      // covered by the edit-mode branch above.
      return withCaption(
        Stack(
          children: [
            player,
            Positioned(
              top: 8,
              right: 8,
              child: Material(
                color: Colors.black54,
                shape: const CircleBorder(),
                child: IconButton(
                  icon: const Icon(Icons.edit, size: 18, color: Colors.white),
                  tooltip: 'Change video',
                  onPressed: () => ephemeral.set(editKey, true),
                ),
              ),
            ),
          ],
        ),
      );
    }

    // Non-owner, no video → the designed placeholder (or nothing).
    if (label.isEmpty && poster.isEmpty) return const SizedBox.shrink();
    return _videoPlaceholder(
      tok,
      height,
      label.isEmpty ? 'Video coming soon' : label,
      poster,
    );
  }

  // A designed "video slot" for a VideoEmbed with no url yet: a play glyph +
  // caption over an optional poster image. Lets authors template the spot now
  // and add the real url later.
  Widget _videoPlaceholder(
    DesignTokens tok,
    double height,
    String label,
    String poster,
  ) {
    final onPoster = poster.isNotEmpty;
    return ClipRRect(
      borderRadius: tok.brFor('card'),
      child: Container(
        height: height,
        width: double.infinity,
        color: tok.surfaceInset,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (onPoster)
              _netImage(
                poster,
                fit: BoxFit.cover,
                placeholder: Container(color: tok.surfaceInset),
                error: Container(color: tok.surfaceInset),
              ),
            if (onPoster) Container(color: Colors.black.withOpacity(0.28)),
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.play_circle_outline,
                    size: 48,
                    color: onPoster ? Colors.white : tok.accentInk,
                  ),
                  SizedBox(height: tok.space('tight')),
                  Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: tok.space('normal'),
                    ),
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: tok.bodyStyle(
                        'sm',
                        weight: 'semibold',
                        color: onPoster ? Colors.white : tok.textMuted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Compact video: a button that opens the player (or the owner's add/replace
  // flow) in a dialog — so a video doesn't have to span a whole row.
  Widget _videoButton(
    BuildContext context,
    DesignTokens tok,
    String? bind,
    bool hasBind,
    String url,
    bool canEdit,
    String poster,
  ) {
    // $state key (durable), not the per-client $local a bare bind defaults to.
    final normalizedBind = hasBind ? _RenderNode._videoBindPaths(bind!).$2 : '';
    final btnLabel = StateResolver.resolveString(node['label'], state);
    final placeholder = StateResolver.resolveString(
      node['placeholder'] ?? node['title'],
      state,
    );

    void openAdd() {
      showDialog(
        context: context,
        useRootNavigator: _ModalScope.useRootNavigator(context),
        builder: (ctx) => Dialog(
          backgroundColor: Colors.transparent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: _VideoAddView(
              tok: tok,
              height: 300,
              label: placeholder.isEmpty
                  ? (url.isEmpty ? 'Add the video' : 'Replace the video')
                  : placeholder,
              poster: poster,
              normalizedBind: normalizedBind,
              onUploadVideo: onUploadVideo,
              onAction: onAction,
              onExit: () => Navigator.of(ctx).pop(),
            ),
          ),
        ),
      );
    }

    void openPlay() {
      showDialog(
        context: context,
        useRootNavigator: _ModalScope.useRootNavigator(context),
        builder: (ctx) => Dialog(
          backgroundColor: Colors.transparent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ClipRRect(
                  borderRadius: tok.brFor('card'),
                  child: media_embed.videoInlineSupported
                      ? media_embed.buildVideoView(url, 380)
                      : _mediaFallback(tok, Icons.play_circle, 'Video', url),
                ),
                if (canEdit)
                  Padding(
                    padding: EdgeInsets.only(top: tok.space('tight')),
                    child: TextButton.icon(
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        openAdd();
                      },
                      icon: const Icon(
                        Icons.edit,
                        size: 16,
                        color: Colors.white,
                      ),
                      label: const Text(
                        'Change video',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    final hasVideo = url.isNotEmpty;
    if (!hasVideo && !canEdit) {
      return OutlinedButton.icon(
        onPressed: null,
        icon: const Icon(Icons.play_circle_outline, size: 18),
        label: Text(placeholder.isEmpty ? 'Video coming soon' : placeholder),
      );
    }
    return FilledButton.icon(
      onPressed: hasVideo ? openPlay : openAdd,
      icon: Icon(
        hasVideo ? Icons.play_arrow : Icons.video_call_outlined,
        size: 18,
      ),
      label: Text(
        hasVideo
            ? (btnLabel.isEmpty ? 'Watch the video' : btnLabel)
            : 'Add video',
      ),
    );
  }

  // ==========================================================================
  // TAGINPUT — free-entry tags bound to a $local LIST. Type + Add (or Enter)
  // appends; tap a chip's × to remove. Declare the bound key as [].
  // ==========================================================================
  Widget _tagInput(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final tags = StateResolver.resolveList(
      bind,
      state,
    ).map((e) => '$e').where((e) => e.isNotEmpty).toList();
    final draftKey = '$path#tagdraft';
    final draft = ephemeral.get<String>(draftKey, '');
    final placeholder = StateResolver.resolveString(node['placeholder'], state);

    void addTag(String v) {
      final tv = v.trim();
      ephemeral.set(draftKey, '');
      if (tv.isEmpty || tags.contains(tv)) return;
      _emitInput(normalized, [...tags, tv]);
    }

    void removeTag(String tag) {
      _emitInput(normalized, tags.where((x) => x != tag).toList());
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (tags.isNotEmpty) ...[
          Wrap(
            spacing: tok.space('tight'),
            runSpacing: tok.space('tight'),
            children: [
              for (final tag in tags)
                Container(
                  padding: tok.padSymmetric(h: 'snug', v: 'xtight'),
                  decoration: BoxDecoration(
                    color: tok.accentSoft,
                    borderRadius: tok.brFor('pill'),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        tag,
                        style: tok.bodyStyle(
                          'sm',
                          weight: 'semibold',
                          color: tok.accentStrong,
                        ),
                      ),
                      SizedBox(width: tok.space('xtight')),
                      GestureDetector(
                        onTap: () => removeTag(tag),
                        child: Icon(
                          Icons.close,
                          size: 15,
                          color: tok.accentStrong,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          SizedBox(height: tok.space('snug')),
        ],
        Row(
          children: [
            Expanded(
              child: TextField(
                key: ValueKey('$draftKey#${tags.length}'),
                onChanged: (v) => ephemeral.set(draftKey, v),
                onSubmitted: addTag,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: placeholder.isEmpty ? 'Add a tag…' : placeholder,
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
            SizedBox(width: tok.space('tight')),
            FilledButton(
              onPressed: () => addTag(draft),
              style: FilledButton.styleFrom(backgroundColor: tok.accent),
              child: const Text('Add'),
            ),
          ],
        ),
      ],
    );
  }

  // ==========================================================================
  // RANGESLIDER — a two-thumb range bound to a $local [low, high] list. min/max
  // set the bounds; optional step. The app reads $local.<key>.0 / .1.
  // ==========================================================================
  Widget _rangeSlider(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final lowB = _optDouble(node['min']) ?? 0;
    final highB = _optDouble(node['max']) ?? 100;
    final raw = StateResolver.resolveList(bind, state);
    var lo = lowB, hi = highB;
    if (raw.length >= 2) {
      final a = raw[0], b = raw[1];
      if (a is num) lo = a.toDouble();
      if (b is num) hi = b.toDouble();
    }
    lo = lo.clamp(lowB, highB);
    hi = hi.clamp(lowB, highB);
    if (lo > hi) {
      final tmp = lo;
      lo = hi;
      hi = tmp;
    }
    final step = _optDouble(node['step']);
    final divisions = (step != null && step > 0)
        ? ((highB - lowB) / step).round()
        : null;
    final dragKey = '$path#drag';
    final dragRaw = ephemeral.get<List?>(dragKey, null);
    final dragRange = (dragRaw != null && dragRaw.length >= 2)
        ? RangeValues(
            (dragRaw[0] as num).toDouble().clamp(lowB, highB).toDouble(),
            (dragRaw[1] as num).toDouble().clamp(lowB, highB).toDouble(),
          )
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${lo.round()} – ${hi.round()}',
          style: tok.bodyStyle('sm', weight: 'semibold'),
        ),
        RangeSlider(
          // Same bright line as Slider: the in-flight range is renderer-owned
          // drag state, committed once on release instead of once per frame.
          values: dragRange ?? RangeValues(lo, hi),
          min: lowB,
          max: highB,
          divisions: divisions,
          activeColor: tok.accent,
          labels: RangeLabels('${lo.round()}', '${hi.round()}'),
          onChanged: (v) => ephemeral.set(dragKey, [v.start, v.end]),
          onChangeEnd: (v) {
            ephemeral.set(dragKey, null);
            onAction?.call('__input_update__', {
              'bind': normalized,
              'value': [v.start, v.end],
            });
          },
        ),
      ],
    );
  }

  // ==========================================================================
  // TREEVIEW — expandable hierarchy. data_source is a list of {id, label,
  // children?}. Expand/collapse is ephemeral; an optional action_id fires the
  // tapped node id. For folders, org charts, nested categories.
  // ==========================================================================
  Widget _treeView(BuildContext context) {
    final tok = t(context);
    final roots = StateResolver.resolveList(
      node['data_source'],
      state,
    ).whereType<Map>().toList();
    if (roots.isEmpty) return const SizedBox.shrink();
    final actionId = node['action_id'] as String?;
    final out = <Widget>[];
    for (final n in roots) {
      out.addAll(_treeNodes(tok, n, 0, actionId));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: out,
    );
  }

  List<Widget> _treeNodes(
    DesignTokens tok,
    Map n,
    int depth,
    String? actionId,
  ) {
    final id = _firstField(n, ['id', 'label']);
    final label = _firstField(n, ['label', 'name', 'title']);
    final children = (n['children'] as List?)?.whereType<Map>().toList() ?? [];
    final hasChildren = children.isNotEmpty;
    final expKey = '$path#tree_${depth}_$id';
    final expanded = ephemeral.get<bool>(expKey, false);
    final out = <Widget>[
      InkWell(
        onTap: () {
          if (hasChildren) ephemeral.set(expKey, !expanded);
          if (actionId != null) onAction?.call(actionId, id);
        },
        child: Padding(
          padding: EdgeInsets.only(
            left: depth * 16.0 + tok.space('xtight'),
            top: tok.space('xtight'),
            bottom: tok.space('xtight'),
          ),
          child: Row(
            children: [
              Icon(
                hasChildren
                    ? (expanded ? Icons.expand_more : Icons.chevron_right)
                    : Icons.remove,
                size: 18,
                color: hasChildren ? tok.text : tok.textFaint,
              ),
              SizedBox(width: tok.space('xtight')),
              Expanded(
                child: Text(
                  label,
                  style: tok.bodyStyle(
                    'md',
                    weight: hasChildren ? 'semibold' : 'normal',
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ];
    if (hasChildren && expanded) {
      for (final c in children) {
        out.addAll(_treeNodes(tok, c, depth + 1, actionId));
      }
    }
    return out;
  }

  // ==========================================================================
  // HEATMAP — a wrap of cells colored by value intensity (activity grids,
  // contribution calendars). data_source is a list of {label?, value}.
  // ==========================================================================
  Widget _heatCell(DesignTokens tok, Map c, num maxV) {
    final vRaw = StateResolver.resolve(c['value'] ?? c['count'], state);
    final v = vRaw is num ? vRaw : 0;
    final intensity = (v / maxV).clamp(0.0, 1.0).toDouble();
    final color = intensity == 0
        ? tok.surfaceInset
        : tok.accent.withOpacity(0.2 + intensity * 0.8);
    final label = _firstField(c, ['label', 'day', 'date']);
    return Tooltip(
      message: label.isEmpty ? '$v' : '$label: $v',
      child: Container(
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(4),
        ),
      ),
    );
  }

  Widget _heatmap(BuildContext context) {
    final tok = t(context);
    final cells = StateResolver.resolveList(
      node['data_source'],
      state,
    ).whereType<Map>().toList();
    if (cells.isEmpty) return const SizedBox.shrink();
    num maxV = 0;
    for (final c in cells) {
      final v = StateResolver.resolve(c['value'] ?? c['count'], state);
      if (v is num && v > maxV) maxV = v;
    }
    if (maxV == 0) maxV = 1;
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [for (final c in cells) _heatCell(tok, c, maxV)],
    );
  }

  // ==========================================================================
  // PAGINATION — prev / "Page X of Y" / next, bound to a 1-based $local page.
  // Pairs with an array_paginate derived key.
  // ==========================================================================
  Widget _pagination(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final totalRaw = StateResolver.resolve(node['total_pages'], state);
    var total = totalRaw is num
        ? totalRaw.toInt()
        : (int.tryParse('${totalRaw ?? ''}') ?? 1);
    if (total < 1) total = 1;
    var cur = int.tryParse(StateResolver.resolveBindString(bind, state)) ?? 1;
    if (cur < 1) cur = 1;
    if (cur > total) cur = total;
    void go(int p) {
      if (p >= 1 && p <= total) {
        onAction?.call('__input_update__', {'bind': normalized, 'value': p});
      }
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          onPressed: cur > 1 ? () => go(cur - 1) : null,
          icon: const Icon(Icons.chevron_left),
        ),
        Text(
          'Page $cur of $total',
          style: tok.bodyStyle('sm', weight: 'semibold'),
        ),
        IconButton(
          onPressed: cur < total ? () => go(cur + 1) : null,
          icon: const Icon(Icons.chevron_right),
        ),
      ],
    );
  }

  // ==========================================================================
  // BANNER — a full-width toned announcement with an optional action and a
  // dismiss (ephemeral). For system notices, upgrade prompts, etc.
  // ==========================================================================
  Widget _banner(BuildContext context) {
    final tok = t(context);
    final dismissKey = '$path#dismissed';
    if (ephemeral.get<bool>(dismissKey, false)) return const SizedBox.shrink();
    final tone = node['tone'] as String? ?? (_hasOwnAccent ? 'accent' : 'info');
    final content = StateResolver.resolveString(
      node['content'] ?? node['title'],
      state,
    );
    final icon = StateResolver.resolveString(node['icon'], state);
    final actionId = node['action_id'] as String?;
    final actionLabel = StateResolver.resolveString(
      node['action_label'],
      state,
    );
    final editingActionLabel =
        EditScope.of(context) &&
        _hostViewer(state) &&
        _stateOwnerKey(node['action_label']) != null;
    final dismissible = node['dismissible'] == true;
    return Container(
      width: double.infinity,
      padding: tok.pad('snug'),
      decoration: BoxDecoration(
        color: tok.toneSoft(tone),
        borderRadius: tok.brFor('control'),
        border: Border.all(color: tok.toneColor(tone).withOpacity(0.3)),
      ),
      child: Row(
        children: [
          if (icon.isNotEmpty) ...[
            // Render via the shared glyph helper so a NAMED icon ("bell",
            // "trophy", "warning") resolves through _iconData like every other
            // component instead of printing its literal name. An emoji ("🎉",
            // "⏸️") still passes straight through as text (runes ≤ 2).
            _glyph(icon, size: 18, color: tok.toneInk(tone)),
            SizedBox(width: tok.space('snug')),
          ],
          Expanded(
            child: _maybeEditableText(
              context,
              display: content,
              style: tok.bodyStyle(
                'sm',
                weight: 'medium',
                color: tok.toneText(tone),
              ),
              expr: node['content'] ?? node['title'],
              slot: 'content',
            ),
          ),
          if (actionId != null && actionLabel.isNotEmpty)
            TextButton(
              onPressed: editingActionLabel
                  ? null
                  : () => onAction?.call(
                      actionId,
                      StateResolver.resolve(node['action_payload'], state),
                    ),
              child: _maybeEditableText(
                context,
                display: actionLabel,
                style: tok.bodyStyle('sm', color: tok.accentInk),
                expr: node['action_label'],
                slot: 'action_label',
              ),
            ),
          if (dismissible)
            IconButton(
              icon: Icon(Icons.close, size: 16, color: tok.toneText(tone)),
              onPressed: () => ephemeral.set(dismissKey, true),
            ),
        ],
      ),
    );
  }

  // ==========================================================================
  // DATERANGEPICKER — pick a start+end date into a $local [start, end] list
  // (ISO yyyy-mm-dd). Read $local.<key>.0 / .1. For reports/filters.
  // ==========================================================================
  Widget _dateRangePicker(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final raw = StateResolver.resolveList(bind, state);
    final startStr = raw.isNotEmpty ? '${raw[0]}' : '';
    final endStr = raw.length > 1 ? '${raw[1]}' : '';
    final ph = StateResolver.resolveString(node['placeholder'], state);
    final label = (startStr.isNotEmpty && endStr.isNotEmpty)
        ? '$startStr  →  $endStr'
        : (ph.isEmpty ? 'Pick a date range' : ph);
    return OutlinedButton.icon(
      icon: const Icon(Icons.date_range, size: 18),
      label: Text(label),
      onPressed: () async {
        final now = DateTime.now();
        final picked = await showDateRangePicker(
          context: context,
          useRootNavigator: _ModalScope.useRootNavigator(context),
          firstDate: DateTime(now.year - 5),
          lastDate: DateTime(now.year + 5),
          initialDateRange: (startStr.isNotEmpty && endStr.isNotEmpty)
              ? DateTimeRange(
                  start: DateTime.tryParse(startStr) ?? now,
                  end: DateTime.tryParse(endStr) ?? now,
                )
              : null,
        );
        if (picked != null) {
          _emitInput(normalized, [
            picked.start.toIso8601String().split('T').first,
            picked.end.toIso8601String().split('T').first,
          ]);
        }
      },
    );
  }

  // ==========================================================================
  // CODEBLOCK — monospace, copyable code/config block with a language label.
  // ==========================================================================
  Widget _codeBlock(BuildContext context) {
    final tok = t(context);
    final code = StateResolver.resolveString(
      node['content'] ?? node['code'],
      state,
    );
    if (code.isEmpty) return const SizedBox.shrink();
    final lang = StateResolver.resolveString(node['language'], state);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: tok.padSymmetric(h: 'snug', v: 'xtight'),
            child: Row(
              children: [
                Text(
                  lang.isEmpty ? 'code' : lang,
                  style: tok.bodyStyle(
                    'xs',
                    weight: 'bold',
                    color: tok.textMuted,
                  ),
                ),
                const Spacer(),
                GestureDetector(
                  onTap: () => Clipboard.setData(ClipboardData(text: code)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.copy, size: 13, color: tok.textMuted),
                      const SizedBox(width: 4),
                      Text(
                        'Copy',
                        style: tok.bodyStyle('xs', color: tok.textMuted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: tok.hairline),
          Padding(
            padding: tok.pad('snug'),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SelectableText(
                code,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 13,
                  height: 1.5,
                  color: tok.text,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
