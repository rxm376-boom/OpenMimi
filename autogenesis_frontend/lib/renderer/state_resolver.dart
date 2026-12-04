/// ============================================================================
/// STATE RESOLVER
/// ============================================================================
///
/// Resolves `$`-paths the AST emits against the merged state map. This is the
/// law for how the declarative tree reads data.
///
/// NAMESPACES (the complete, closed set the AST may reference):
///   $state.<path>     shared, server-authoritative, synced across all clients
///   $local.<path>     per-client, meaningful, observable by actions/derived
///   $context.<path>   read-only request context (caller_id, is_owner, the
///                     caller_<social> stamps, ...)
///   $item.<path>      the current row inside a List/Table template — the
///                     DEFAULT iterator name; a List/Table that declares its
///                     own iterator (e.g. "post") injects that name as a
///                     $-root instead ("$post.title"), so any $-root present
///                     in the merged map resolves.
///   $profile.owner.<field>  owner-fill profile primitive (Phase 3): the BUILD
///                     OWNER's platform handle (venmo/instagram/...). Read-only,
///                     resolved from the join payload; empty triggers the
///                     renderer's needing-action fallback (owner sees an "add
///                     your X" chip, everyone else sees nothing).
///   $now              synthetic ISO-8601 clock root, read at render time.
///                     Keeps relative_time / Countdown live WITHOUT synced
///                     state — another client computing $now changes nothing
///                     shared, so this is presentation, not state.
///   $member.<idField>.<facet>  CAPABILITY LAYER (Phase 4): another member's
///                     projected display facet. <idField> is either a bare
///                     field name holding the member id, resolved through the
///                     implicit chain $item → $local → $state (a row's
///                     created_by, or a MemberPicker's $local bind), or an
///                     explicit $-rooted path ("$local.pick") handled by the
///                     dedicated _memberRefPath/_inlineMemberRef regexes; the
///                     value is read from the server-projected $members
///                     directory, so visibility is already enforced
///                     server-side (a denied facet is simply absent).
///   $members          the projected member-facet directory backing $member.*
///                     (shipped at join). A lookup table, rarely bound
///                     directly.
///
/// There is deliberately NO namespace for ephemeral renderer state (hover,
/// focus, accordion-open-for-polish, animation). That state lives only inside
/// renderer widgets and is unaddressable here. THIS IS THE ENFORCEMENT of the
/// architecture's bright line: if the AST can name it, it is synced/meaningful
/// state, never ephemeral. The moment an author needs logic to observe a piece
/// of state, they must put it in $local — at which point it gets a path here.
///
/// The merged map (assembled in miniapp_screen.dart) looks like:
///   {
///     "$state":   { ...shared state + server-computed derived keys },
///     "$local":   { ...per-client local state },
///     "$context": { "caller_id": ..., "is_owner": ... },
///     "$members": { ...projected member-facet directory },
///     "$profile": { "owner": { ...owner handles } },
///     "$item":    <injected by List/Table for the current row, when present>,
///   }
/// ($now is synthesized inside _resolvePath, not stored in the map.)
///
/// NOTE: unlike the legacy resolver, we do NOT spread shared state at the root
/// and we do NOT default bare keys to $state. Bare keys are a hard error class
/// the validator rejects; here they resolve to null so a stray bare reference
/// renders empty rather than silently reading shared state. Inputs MUST bind to
/// an explicit namespace (almost always $local.*).
/// ============================================================================

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import 'renderer_clock.dart';

class StateResolver {
  /// Resolve a value against the merged state map.
  ///
  /// - A bare `$`-path (the whole string is one path) returns the typed value
  ///   (may be a Map, List, num, bool, or String).
  /// - A string containing inline `$paths` returns the interpolated string.
  /// - Any non-string, or a string with no `$`, passes through unchanged.
  static dynamic resolve(dynamic value, Map<String, dynamic> state) {
    if (value == null) return null;
    if (value is! String) return value;

    // Formatter pipe: "$state.cost | currency", "$item.created_at | relative_time",
    // "$state.n | pluralize:item:items". A closed set of display formatters
    // (see [Formatters]) — declarative presentation, never computation. Only the
    // whole-string single-path form is piped; the path before the first '|' must
    // be a bare path (or $now).
    if (value.contains('|')) {
      final segs = value.split('|').map((s) => s.trim()).toList();
      final head = segs.first;
      final tail = segs.sublist(1);
      // EVERY tail segment must NAME a real formatter. Without this check a
      // string like "$item.price | currency \u00b7 $item.stock in stock" took this
      // whole-string path, applied the entire tail as ONE unknown formatter
      // name, and fell through to toString() -- rendering the bare "1.5" and
      // silently eating both the currency format and every literal word after
      // it. A tail that is not a pure formatter chain means the string is
      // inline prose, which the interpolation branch below handles correctly
      // (it formats each embedded path on its own and leaves words literal).
      if (segs.length >= 2 &&
          (head == r'$now' ||
              _barePath.hasMatch(head) ||
              _memberRefPath.hasMatch(head)) &&
          // …and none of them carries another value. F72 (Journey 65):
          // "$r.starts_at | date:weekday_date · $r.starts_at | date:time"
          // read "date:weekday_date · $r.starts_at" as one date formatter
          // with odd arguments, so a run card said its day and never its
          // time. Two values with their own pipes are inline text.
          tail.every((f) => !f.contains(r'$') && Formatters.isKnown(f))) {
        dynamic v = _resolvePath(head, state);
        for (final f in tail) {
          if (f.isNotEmpty) v = Formatters.apply(v, f);
        }
        return v;
      }
    }

    // Whole-string single path, e.g. "$state.foo.bar" or "$item.title".
    // ($member refs may embed a $-rooted <ref> segment, so they carry their
    // own regex — see _memberRefPath.)
    if (_barePath.hasMatch(value) || _memberRefPath.hasMatch(value)) {
      return _resolvePath(value, state);
    }

    // Inline interpolation: "Score: $item.home - $item.away". Each embedded path
    // may carry its OWN formatter pipe(s) — "of $goal.target | currency target"
    // formats just the value and leaves the surrounding words ("of", "target")
    // literal. (Without this the "| currency" prints verbatim.)
    if (value.contains(r'$')) {
      // $member pass FIRST (mirrors the server's ordering): a $-rooted member
      // ref embeds a $local/$state token as its <ref>, so it must resolve as
      // a whole before the general pass rewrites the inner token. Plain
      // member refs skip this and keep _inlineFmtPath's formatter support.
      var s = value;
      if (s.contains(r'$member.$')) {
        s = s.replaceAllMapped(_inlineMemberRef, (m) {
          return _inlineText(_resolvePath(m.group(0)!, state));
        });
      }
      String interpolate(String piece) => piece.replaceAllMapped(_inlineFmtPath, (m) {
        dynamic v = _resolvePath(m.group(1)!, state);
        final pipes = m.group(2) ?? '';
        if (pipes.isNotEmpty) {
          for (final f in pipes.split('|')) {
            final fn = f.trim();
            if (fn.isNotEmpty) v = Formatters.apply(v, fn);
          }
        }
        return _inlineText(v);
      });

      // A LINE OF FACTS LEAVES OUT THE ONES THAT AREN'T THERE (owner, Oct 1
      // 2026). "$d.name · serves $d.serves · $d.dietary" read "Jordan Lee ·
      // serves  · vegetarian" when nobody said how many it serves. In a
      // " · "-separated line, a piece whose every value is empty is dropped
      // with its words and its separator.
      if (s.contains(' · ')) {
        return [
          for (final piece in s.split(' · '))
            if (!_emptyPiece(piece, state)) interpolate(piece),
        ].join(' · ');
      }
      return interpolate(s);
    }

    return value;
  }

  /// True when [piece] binds at least one value and every one of them is
  /// empty (nothing, blank, or an empty list).
  static bool _emptyPiece(String piece, Map<String, dynamic> state) {
    final paths = _inlineFmtPath.allMatches(piece).toList();
    if (paths.isEmpty) return false;
    for (final m in paths) {
      final v = _resolvePath(m.group(1)!, state);
      if (v == null) continue;
      if (v is String && v.trim().isEmpty) continue;
      if (v is List && v.isEmpty) continue;
      if (v is Map && v.isEmpty) continue;
      return false;
    }
    return true;
  }

  /// A value set INTO a sentence. A list reads as its items joined
  /// ("vegetarian, vegan"), never as Dart's "[vegetarian, vegan]" – a
  /// MultiSelect's answer printed with its brackets on the potluck's menu
  /// (walk, Oct 1 2026).
  static String _inlineText(dynamic v) {
    if (v == null) return '';
    if (v is List) {
      return v.where((e) => e != null && e.toString().trim().isNotEmpty).map((e) => e.toString()).join(', ');
    }
    return v.toString();
  }

  static String resolveString(dynamic value, Map<String, dynamic> state) {
    return _inlineText(resolve(value, state));
  }

  /// Resolve a list-typed binding (for List/Table/Chart data sources).
  /// Returns an empty list rather than null so callers can iterate safely.
  static List<dynamic> resolveList(dynamic value, Map<String, dynamic> state) {
    final resolved = resolve(value, state);
    if (resolved is List) return resolved;
    return const [];
  }

  /// Resolve a boolean binding (for `show`, `is_open` when bound, etc.).
  /// Truthiness: true, non-zero number, non-empty string/list/map.
  static bool resolveBool(dynamic value, Map<String, dynamic> state) {
    // A CONDITIONAL string ("$item.stock == 0") is a GATE, not a value. Before
    // this it fell through to inline interpolation, produced the literal
    // "24 == 0", and that non-empty string read as TRUE -- so every such gate
    // silently inverted (a sold-out check disabled every row instead of none).
    // Route it through the closed comparison vocabulary below; fail to false
    // when it does not fit. Callers needing the other safe direction (a `show`
    // must stay VISIBLE when unparseable) use resolveGate.
    if (value is String && _hasGateOp.hasMatch(value)) {
      return tryGate(value, state) ?? false;
    }
    final resolved = resolve(value, state);
    if (resolved == null) return false;
    if (resolved is bool) return resolved;
    if (resolved is num) return resolved != 0;
    if (resolved is String) {
      final s = resolved.toLowerCase();
      return s.isNotEmpty && s != 'false' && s != '0';
    }
    if (resolved is List) return resolved.isNotEmpty;
    if (resolved is Map) return resolved.isNotEmpty;
    return true;
  }

  // --------------------------------------------------------------------------
  // GATES  (the closed conditional vocabulary)
  //
  // A gate prop -- "show" / "visible_when" / "hidden_when" / "disabled_when" /
  // "disabled" -- accepts a plain truthy binding, a negated binding, or ONE
  // bounded comparison, optionally joined by a SINGLE level of && or || (never
  // both mixed). That is exactly the expressive power of the all_of / any_of
  // derived kinds, so the two vocabularies agree and an author can move a gate
  // between them without changing its meaning.
  //
  //     "$state.published"            "!$item.done"
  //     "$item.stock == 0"            "$state.phase != draft"
  //     "$item.qty > 0 && $item.active"
  //
  // This is NOT an expression evaluator: no arithmetic, no function calls, no
  // nesting, no parentheses, no user code. It is a PREDICATE over values the
  // resolver has already resolved -- which is what a gate is. Anything richer
  // belongs in derived_keys.
  //
  // Why it lives in the renderer rather than derived_keys: derived_keys are
  // top-level and computed over $state, so a row-scoped gate inside a List
  // template ($item.*) has no derived key it can reach. Forcing that case
  // through array_compute_field means every list with a per-row gate carries a
  // parallel derived array and repair must rewrite data_source chains. A
  // bounded comparison is finite, declarative, portable, fully understood by
  // the platform, and behaves identically for every app -- renderer-owned.
  //
  // FAIL-SAFE: an unparseable gate is treated as ABSENT, never as truthy. The
  // old behaviour interpolated it into a non-empty literal that always read
  // true, which inverted the gate silently. UiExpressionValidator rejects
  // anything outside this grammar at build time, so it cannot ship.
  // --------------------------------------------------------------------------

  /// Cheap pre-test: does this string carry a comparison/boolean operator?
  /// A single '|' is the formatter pipe, so only a doubled '||' counts.
  static final RegExp _hasGateOp = RegExp(r'(==|!=|>=|<=|&&|\|\||[<>])');

  /// One gate term: an optional '!', a $path, and an optional comparison.
  static final RegExp _cmp =
      RegExp(r'^(!?\s*\$[a-zA-Z_]\w*(?:\.\w+)*)\s*(?:(==|!=|>=|<=|>|<)\s*(.*))?$');

  /// Evaluate a gate, or return null when it is not a gate this vocabulary
  /// understands -- so each caller can pick its own safe direction.
  static bool? tryGate(dynamic value, Map<String, dynamic> state) {
    if (value == null) return null;
    if (value is bool) return value;
    if (value is! String) return resolveBool(value, state);
    final expr = value.trim();
    if (expr.isEmpty) return null;

    // A single level of && or ||, never mixed -- mirrors all_of / any_of, and
    // mirrors AstRepair.gate_spec/1, which refuses mixed operators too.
    final hasAnd = expr.contains('&&');
    final hasOr = expr.contains('||');
    if (hasAnd && hasOr) return null;
    if (hasAnd || hasOr) {
      final terms = <bool>[];
      for (final part in expr.split(hasAnd ? '&&' : '||')) {
        final t = tryGate(part.trim(), state);
        if (t == null) return null; // one bad term poisons the whole gate
        terms.add(t);
      }
      if (terms.isEmpty) return null;
      return hasAnd ? terms.every((t) => t) : terms.any((t) => t);
    }

    final m = _cmp.firstMatch(expr);
    if (m == null) {
      // No leading $path. A bare truthy binding is fine; anything carrying an
      // operator we could not parse is NOT, and must not be guessed at.
      return _hasGateOp.hasMatch(expr) ? null : resolveBool(expr, state);
    }

    var lhsPath = m.group(1)!.trim();
    final negated = lhsPath.startsWith('!');
    if (negated) lhsPath = lhsPath.substring(1).trim();
    final op = m.group(2);

    if (op == null) {
      final b = resolveBool(lhsPath, state);
      return negated ? !b : b;
    }
    // "!$a == b" has no unambiguous reading; make the author write one.
    if (negated) return null;

    final rhsRaw = (m.group(3) ?? '').trim();
    if (rhsRaw.isEmpty) return null;
    return _compare(_resolvePath(lhsPath, state), op, _gateLiteral(rhsRaw, state));
  }

  /// Resolve a gate to a bool, using [orElse] when the gate is absent or the
  /// vocabulary cannot parse it. Callers pass the PERMISSIVE direction (show:
  /// true, disabled: false) so a malformed gate never hides content or bricks a
  /// control -- it degrades to "no gate", which is visible and inspectable.
  static bool resolveGate(
    dynamic value,
    Map<String, dynamic> state, {
    required bool orElse,
  }) {
    final r = tryGate(value, state);
    if (r != null) return r;
    if (value != null && value is String && value.trim().isNotEmpty) {
      debugPrint(
        'Unsupported gate expression "$value" -- treated as absent. '
        'Gates accept a truthy \$-path, "!\$path", or one comparison '
        '(== != > >= < <=), joined by a single level of && or ||.',
      );
    }
    return orElse;
  }

  /// The right-hand side of a comparison: a $path, a quoted string, a number,
  /// true/false/null, or a bare word compared as a string.
  static dynamic _gateLiteral(String raw, Map<String, dynamic> state) {
    final t = raw.trim();
    if (t.startsWith(r'$')) return _resolvePath(t, state);
    if (t.length >= 2 &&
        ((t.startsWith('"') && t.endsWith('"')) ||
            (t.startsWith("'") && t.endsWith("'")))) {
      return t.substring(1, t.length - 1);
    }
    if (t == 'true') return true;
    if (t == 'false') return false;
    if (t == 'null' || t == 'nil') return null;
    return num.tryParse(t) ?? t;
  }

  static bool _compare(dynamic a, String op, dynamic b) {
    final na = _gateNum(a);
    final nb = _gateNum(b);
    switch (op) {
      case '==':
        if (na != null && nb != null) return na == nb;
        return _gateScalar(a) == _gateScalar(b);
      case '!=':
        if (na != null && nb != null) return na != nb;
        return _gateScalar(a) != _gateScalar(b);
      case '>':
        return (na != null && nb != null) && na > nb;
      case '>=':
        return (na != null && nb != null) && na >= nb;
      case '<':
        return (na != null && nb != null) && na < nb;
      case '<=':
        return (na != null && nb != null) && na <= nb;
    }
    return false;
  }

  static num? _gateNum(dynamic v) {
    if (v is num) return v;
    if (v is String) return num.tryParse(v.trim());
    return null;
  }

  /// An absent field and a blank one read the same to an author writing
  /// `$item.status == ""`, so null collapses to the empty string.
  static String _gateScalar(dynamic v) => v == null ? '' : v.toString();

  // --------------------------------------------------------------------------
  // BIND RESOLUTION
  //
  // A `bind` names where an input writes. We require an explicit namespace.
  // For backward tolerance during authoring, a bare bind is treated as $local
  // (NOT $state as the legacy resolver did) — per-client is the safe default
  // for input drafts and the only namespace inputs should ever target.
  // --------------------------------------------------------------------------

  /// Normalize a bind string to a fully-namespaced path.
  /// "draft" -> "$local.draft"; "$local.draft" -> unchanged.
  static String normalizeBind(String bind) {
    if (bind.isEmpty) return bind;
    if (bind.startsWith(r'$')) return bind;
    return '\$local.$bind';
  }

  static dynamic resolveBind(String bind, Map<String, dynamic> state) {
    if (bind.isEmpty) return null;
    return resolve(normalizeBind(bind), state);
  }

  static String resolveBindString(String bind, Map<String, dynamic> state) {
    final resolved = resolveBind(bind, state);
    return resolved == null ? '' : resolved.toString();
  }

  // --------------------------------------------------------------------------
  // PATH RESOLUTION
  // --------------------------------------------------------------------------

  // A path is dot-JOINED word segments and can never END with a dot. The old
  // greedy class ([\w.]*) swallowed sentence punctuation — "Hi $state.name."
  // captured "name." → a bogus empty trailing segment → null → rendered
  // "Hi ." Mirrors the server's inject_state_into_string fix exactly.
  static final RegExp _barePath = RegExp(r'^\$[a-zA-Z_]\w*(?:\.\w+)*$');

  // $member is the ONE root whose segments may themselves be $-rooted — the
  // <ref> half of $member.<ref>.<facet> can name an absolute path like
  // "$local.funniest_pick" (a MemberPicker bind) or "$state.assignee_id".
  // The general path regexes above deliberately reject '$' inside segments
  // (their fix history is about sentence punctuation), so member refs get
  // their own whole-string and inline forms, mirroring the server's
  // inject_state_into_string which also runs its $member pass FIRST with a
  // [$\w]-permissive segment class.
  static final RegExp _memberRefPath =
      RegExp(r'^\$member\.\$?[a-zA-Z_]\w*(?:\.\$?[a-zA-Z_]\w*)*\.\w+$');

  // Inline form: ONLY $-rooted refs ("$member.$local.pick.name"). A plain
  // inline ref ("$member.pick.name") is already matched — pipes and all — by
  // _inlineFmtPath below; routing it through this pre-pass would strand its
  // formatter chain as literal text. The pre-pass exists solely for the
  // shape the general regex cannot tokenize (a '$' inside a segment).
  static final RegExp _inlineMemberRef =
      RegExp(r'\$member\.\$[a-zA-Z_]\w*(?:\.\$?[a-zA-Z_]\w*)*\.\w+');

  // Embedded path + optional formatter pipe(s): captures "$goal.target" in
  // group 1 and " | currency" (chainable) in group 2; trailing plain words are
  // left untouched.
  static final RegExp _inlineFmtPath =
      RegExp(r'(\$[a-zA-Z_]\w*(?:\.\w+)*)((?:\s*\|\s*[a-zA-Z_][\w:]*)*)');

  static dynamic _resolvePath(String path, Map<String, dynamic> state) {
    final parts = path.substring(1).split('.'); // drop leading '$'
    if (parts.isEmpty) return null;

    // $now is a synthetic, always-available clock root (ISO-8601). It is read
    // at render time, so relative_time / Countdown stay live without any synced
    // state. Another client computing $now does not change shared state, so this
    // is correctly NOT part of the merged map.
    if (parts.first == 'now') {
      // PLAY-IT-THROUGH-PLAN §2.3: a panel drawn at another moment carries
      // it in its private state copy; every real page reads the device.
      final now = rendererNowFromState(state);
      // Bare $now stays the ISO-8601 clock root (relative_time / Countdown read
      // it raw). Optional facets expose device-local wall-clock parts so
      // declarative UI can greet by time of day or gate on the hour without a
      // synced timer — still renderer-owned, never part of shared state.
      if (parts.length >= 2) {
        switch (parts[1]) {
          case 'hour':
            return now.hour; // 0–23
          case 'minute':
            return now.minute;
          case 'weekday':
            return now.weekday; // 1 = Mon … 7 = Sun
          case 'greeting':
            final h = now.hour;
            if (h < 12) return 'Good morning';
            if (h < 18) return 'Good afternoon';
            return 'Good evening';
        }
      }
      return now.toIso8601String();
    }

    // CAPABILITY LAYER (Phase 4): $member.<idField>.<facet>. Look up <idField>
    // in the current scope ($item row first, then $state) to get a member_id,
    // then read the projected facet from the shipped $members directory (keys
    // stringified). Denied/absent → "" (the directory already omits what this
    // viewer can't see; mediated facets never appear). LIVE: the directory is a
    // fresh server projection, so a renamed member updates old records for free.
    if (parts.first == 'member' && parts.length >= 3) {
      final facet = parts.last;
      final idPath = parts.sublist(1, parts.length - 1);
      final id = _resolveMemberId(idPath, state);
      if (id == null || id == '') return '';
      final dir = state[r'$members'];
      if (dir is Map) {
        final entry = dir[id.toString()];
        if (entry is Map) return _asStringMap(entry)[facet] ?? '';
      }
      return '';
    }

    final root = '\$${parts.first}';

    // Resolve into any $-namespace that is actually present in the state map.
    // The canonical ones ($state/$local/$context/$item) are always candidates;
    // List/Table also inject their declared iterator name (e.g. $post, $contact),
    // so we allow any $-root that exists in state. Bare keys (no $) are still a
    // hard miss → null, so a stray reference renders empty rather than leaking
    // shared state.
    if (state.containsKey(root)) {
      final ns = state[root];
      if (ns is Map) {
        return _deepGet(_asStringMap(ns), parts.sublist(1));
      }
      // Root present but not a map (e.g. a scalar injected directly) — if the
      // path is just the root, return it. `.value` on a scalar row is the row
      // itself: List's own comment promised it, and a fixture's "$opt.value"
      // over ["Home", "Draw", "Away"] drew blank buttons that sent null
      // (MANUAL-LIFECYCLE-AUDIT F53). Any other path is null.
      if (parts.length == 1) return ns;
      return (parts.length == 2 && parts[1] == 'value' && ns != null && ns is! List) ? ns : null;
    }

    // Unknown root (bare key, typo, or a namespace not present in this scope,
    // like $item outside a list) → null rather than leaking shared state.
    return null;
  }

  // Resolve a $member idField path to a member_id: the current row ($item)
  // first, then $state. Returns null when the field is absent in both.
  static dynamic _resolveMemberId(List<String> idPath, Map<String, dynamic> state) {
    // Explicit $-rooted ref ("$local.funniest_pick", "$state.assignee_id"):
    // an absolute path, not a row field — resolve it against that namespace
    // directly. This is how a MemberPicker bind is read back outside a row.
    if (idPath.isNotEmpty && idPath.first.startsWith(r'$')) {
      final ns = state[idPath.first];
      if (ns is Map) {
        return idPath.length == 1
            ? null
            : _deepGet(_asStringMap(ns), idPath.sublist(1));
      }
      return null;
    }
    final item = state[r'$item'];
    if (item is Map) {
      final v = _deepGet(_asStringMap(item), idPath);
      if (v != null) return v;
    }
    // $local before $state: picker binds live in $local, and a bare ref
    // ("$member.funniest_pick.name") should find the viewer's own draft pick
    // before falling back to a same-named shared key.
    final loc = state[r'$local'];
    if (loc is Map) {
      final v = _deepGet(_asStringMap(loc), idPath);
      if (v != null) return v;
    }
    final st = state[r'$state'];
    if (st is Map) {
      final v = _deepGet(_asStringMap(st), idPath);
      if (v != null) return v;
    }
    return null;
  }

  static dynamic _deepGet(dynamic data, List<String> keys) {
    if (keys.isEmpty) return data;
    if (data is! Map) {
      // Allow numeric indexing into lists: $state.items.0.title
      if (data is List) {
        final idx = int.tryParse(keys.first);
        if (idx != null && idx >= 0 && idx < data.length) {
          return _deepGet(data[idx], keys.sublist(1));
        }
      }
      // A SCALAR's ".value" IS the scalar. Rows of a plain string array used to
      // be injected as {'value': row}, so "$item.value" is a spelling already
      // in the wild. The renderer now injects the scalar raw (see _list's
      // buildRow), and this keeps the old spelling resolving instead of
      // silently going null.
      if (data != null && keys.first == 'value') {
        return _deepGet(data, keys.sublist(1));
      }
      return null;
    }
    final next = data[keys.first];
    if (keys.length == 1) return next;
    return _deepGet(next, keys.sublist(1));
  }

  static Map<String, dynamic> _asStringMap(Map m) =>
      m.map((k, v) => MapEntry(k.toString(), v));
}

/// ============================================================================
/// FORMATTERS  (the closed display-formatting vocabulary)
/// ============================================================================
///
/// Applied via the binding pipe, e.g. "$state.price | currency". These are PURE
/// presentation: a value in, a string out. They add no computation to the tree
/// — there are no operators, branches, or user code, just a fixed menu of named
/// formats with optional positional args after a colon ("currency:EUR",
/// "truncate:80", "date:MMM d, y", "pluralize:item:items").
class Formatters {
  // CAPABILITY LAYER (Phase 2): the viewer's derived currency (ISO-4217), set
  // once from $context.caller_currency so a bare "| currency" pipe localizes to
  // the viewer instead of hardcoding USD. Intl.defaultLocale (set alongside)
  // drives the number/date pipes. Both are viewer presentation, never synced.
  static String defaultCurrency = 'USD';

  /// THE EVENT'S OWN CURRENCY, which is what a bare "| currency" now formats
  /// in — because every money number on an event page is the EVENT's money: a
  /// per-head cost, a target, a settlement, a price. Showing a £5 event as
  /// "$5" to an American viewer is not a localization nicety, it is a wrong
  /// fact about money, and it is what the pulse, the desk and the share card
  /// already refuse to do (Autogenesis.Money). The viewer's own currency
  /// remains the fallback for an event that declares none.
  ///
  /// A PROVIDER, not a value: the build map it comes from is re-assigned in
  /// ten places, and a static synced at each of them is exactly the drift this
  /// codebase keeps removing. Set once at join, cleared on leave.
  static String Function()? eventCurrencyProvider;

  static String? get eventCurrency {
    try {
      final c = eventCurrencyProvider?.call();
      return (c == null || c.isEmpty) ? null : c.toUpperCase();
    } catch (_) {
      return null;
    }
  }

  /// Device-clock skew vs the SERVER clock, in ms (positive = device ahead).
  /// Derived once per join from the reply's `server_now_ms`. Server state
  /// stamps ("$now", started_at) and server-recorded durations (date_diff)
  /// all live on the server clock — any renderer math that subtracts a
  /// server stamp from the local clock must go through [serverNow] or the
  /// difference silently absorbs the skew (the classic symptom: a running
  /// walk timer that shows 5s more than the saved walk's duration).
  static int clockSkewMs = 0;

  /// "Now" on the server's clock: the local instant corrected by the skew
  /// measured at join. Includes ~half-RTT of noise, which is negligible next
  /// to the multi-second skew of an unsynced device clock.
  static DateTime serverNow() =>
      DateTime.now().subtract(Duration(milliseconds: clockSkewMs));

  /// Configure the viewer's locale + currency from a join/state $context map.
  /// No-op for absent/blank facets, so a build without them keeps the defaults.
  static void configureFrom(Map<String, dynamic>? context) {
    if (context == null) return;
    final loc = context['caller_locale'];
    if (loc is String && loc.isNotEmpty) Intl.defaultLocale = loc;
    final cur = context['caller_currency'];
    if (cur is String && cur.isNotEmpty) defaultCurrency = cur.toUpperCase();
    final srv = context['server_now_ms'];
    if (srv is num && srv > 0) {
      clockSkewMs = DateTime.now().millisecondsSinceEpoch - srv.toInt();
    }
  }

  /// The closed set of formatter NAMES (the part before any ':' args). This is
  /// the same list the switch in [apply] handles -- keep them in step.
  static const Set<String> names = {
    'currency',
    'number',
    'percent',
    'round',
    'date',
    'relative_time',
    'relative',
    'truncate',
    'pluralize',
    'uppercase',
    'lowercase',
    'capitalize',
    'count',
    'array_count',
    'length',
    'duration',
  };

  /// True when [spec] names a real formatter (args after ':' are ignored, so
  /// "date:MMM d, y" is known). The resolver uses this to tell a formatter PIPE
  /// from a literal '|' in prose: every segment after the first '|' must be a
  /// known formatter, otherwise the string is inline text and each embedded
  /// path is formatted on its own instead of the whole tail being swallowed as
  /// one bogus formatter name.
  static bool isKnown(String spec) {
    final colon = spec.indexOf(':');
    final name = (colon == -1 ? spec : spec.substring(0, colon)).trim();
    return names.contains(name);
  }

  static String apply(dynamic value, String spec) {
    final colon = spec.indexOf(':');
    final name = (colon == -1 ? spec : spec.substring(0, colon)).trim();
    final args = colon == -1
        ? const <String>[]
        : spec.substring(colon + 1).split(':').map((s) => s.trim()).toList();

    switch (name) {
      case 'currency':
        // An explicit code still wins ("currency:EUR"); with none, the event's
        // own currency, and the viewer's only when the event declares none.
        return _currency(
            value,
            args.isNotEmpty ? args[0] : (eventCurrency ?? defaultCurrency),
            args.length > 1 ? int.tryParse(args[1]) : null);
      case 'number':
        return _number(value, args.isNotEmpty ? int.tryParse(args[0]) : null);
      case 'percent':
        return _percent(value, args.isNotEmpty ? (int.tryParse(args[0]) ?? 0) : 0);
      case 'round':
        return _number(value, args.isNotEmpty ? (int.tryParse(args[0]) ?? 0) : 0);
      case 'date':
        return _date(value, args.isNotEmpty ? args[0] : 'medium');
      case 'relative_time':
      case 'relative':
        return _relative(value);
      case 'truncate':
        return _truncate(value, args.isNotEmpty ? (int.tryParse(args[0]) ?? 80) : 80);
      case 'pluralize':
        return _pluralize(value, args);
      case 'duration':
        // A count of SECONDS → a human duration: "42s", "12m 34s", "1h 05m",
        // "2d 3h". The read-side twin of the date_diff action's unit:"seconds"
        // — store one number, display it humanely, never store a second
        // pre-formatted copy of the same fact. "duration:m" treats the value
        // as MINUTES instead (for legacy fields that stored minutes).
        return _duration(value, args.isNotEmpty ? args[0] : 's');
      case 'uppercase':
        return value == null ? '' : value.toString().toUpperCase();
      case 'lowercase':
        return value == null ? '' : value.toString().toLowerCase();
      case 'capitalize':
        return _capitalize(value);
      case 'count':
      case 'array_count':
      case 'length':
        // Length of a bound list/map — the pipe spelling of the array_count
        // derivation. Models reach for the same name in both vocabularies;
        // honoring it beats dumping a serialized array into a stat card.
        if (value == null) return '0';
        if (value is List) return value.length.toString();
        if (value is Map) return value.length.toString();
        return value.toString().isEmpty ? '0' : '1';
      default:
        // UNKNOWN FORMATTER — only reachable from the INLINE branch, which
        // applies each embedded path's pipes without an isKnown gate (the
        // whole-string branch already refuses a chain containing one).
        //
        // It used to render a collection's LENGTH here, reasoning that a count
        // was "the only reading that isn't garbage on screen". A shipped build
        // disproved that: a fabricated join,
        //   "$state.students | find:id=$item.student_id | get:name"
        // put a LIST in front of an unknown name and rendered "1" — which then
        // read as a plausible data point next to the leftover "=" and a raw
        // uuid ("1=29970cd7-…"). Wrong data that looks right is strictly worse
        // than absent data: it is unreportable by the person seeing it.
        //
        // So: never invent a number. An unknown formatter over a collection
        // renders EMPTY, which reads as "missing" — which is the truth. Scalars
        // still pass through, since the underlying value is at least real.
        // (count / array_count / length are REAL formatters with their own
        // cases above; asking for a count still works.)
        if (value == null) return '';
        if (value is List || value is Map) return '';
        return value.toString();
    }
  }

  static num? _num(dynamic v) {
    if (v is num) return v;
    if (v is String) return num.tryParse(v.replaceAll(RegExp(r'[^0-9.\-]'), ''));
    return null;
  }

  static String _number(dynamic v, int? decimals) {
    final n = _num(v);
    if (n == null) return v == null ? '' : v.toString();
    try {
      final d = decimals ?? (n == n.roundToDouble() ? 0 : 2);
      final f = NumberFormat.decimalPattern(Intl.defaultLocale)
        ..minimumFractionDigits = d
        ..maximumFractionDigits = d;
      return f.format(n);
    } catch (_) {
      return n.toString();
    }
  }

  static const _symbols = {
    'USD': '\$', 'EUR': '€', 'GBP': '£', 'JPY': '¥', 'CAD': '\$', 'AUD': '\$',
      'MXN': '\$',
    'BRL': 'R\$',
    'INR': '₹',
};

  /// MONEY FOR A COMPONENT THAT PRINTS ITS OWN AMOUNTS (Settlement, Cart).
  ///
  /// The CURRENCY pass settled what money on an event page is: the EVENT's, and
  /// `$context.event.currency` publishes it as an ISO-4217 CODE. But components
  /// that format their own totals each kept a private answer — Settlement
  /// prepended its `currency` prop verbatim and defaulted to "$", Cart sniffed a
  /// symbol off the first price string and defaulted to "$" — so a London event
  /// showed "GBP12.50" when it bound the platform's fact, and "$12.50" when it
  /// bound nothing. Both are the wrong fact about money, which is the thing that
  /// pass removed from three clients.
  ///
  /// Takes a CODE ("GBP"), a bare symbol somebody typed ("£"), or nothing, and
  /// falls back to the event's currency then the viewer's.
  static String money(dynamic v, [String declared = '']) {
    final d = declared.trim();

    if (d.isEmpty) return _currency(v, eventCurrency ?? defaultCurrency);
    if (RegExp(r'^[A-Za-z]{3}$').hasMatch(d)) return _currency(v, d);

    final n = _num(v);
    return n == null ? '' : '$d${n.toStringAsFixed(2)}';
  }

  /// The symbol for an ISO code, or "" when this table has never heard of it.
  /// PUBLIC because the renderer had a SECOND copy of this map for PayButton's
  /// label — same entries, three codes further on — and two tables of one fact is
  /// the drift this codebase keeps removing.
  static String symbolFor(String code) => _symbols[code.toUpperCase()] ?? '';

  static String _currency(dynamic v, String code, [int? decimals]) {
    final n = _num(v);
    if (n == null) return v == null ? '' : v.toString();
    try {
      final up = code.toUpperCase();
      final d = decimals ?? (up == 'JPY' ? 0 : 2);
      final f = NumberFormat.currency(
        locale: Intl.defaultLocale,
        symbol: _symbols[up] ?? up,
        decimalDigits: d,
      );
      return f.format(n);
    } catch (_) {
      final sym = _symbols[code.toUpperCase()] ?? '';
      return '$sym$n';
    }
  }

  static String _percent(dynamic v, int decimals) {
    final n = _num(v);
    if (n == null) return v == null ? '' : v.toString();
    return '${_number(n, decimals)}%';
  }

  // Seconds (or minutes with unit 'm') → compact human duration. Two units
  // max — "1h 05m", never "1h 05m 33s" — because a duration on a card is a
  // summary, not a stopwatch face (Timer owns the ticking readout). Zero and
  // garbage degrade to "0s" rather than blanking a row.
  static String _duration(dynamic v, String unit) {
    var n = v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '');
    if (n == null || n.isNaN || n < 0) return '0s';
    var secs = (unit == 'm' ? n * 60 : n).round();
    final d = secs ~/ 86400;
    secs %= 86400;
    final h = secs ~/ 3600;
    secs %= 3600;
    final m = secs ~/ 60;
    final s = secs % 60;
    if (d > 0) return h > 0 ? '${d}d ${h}h' : '${d}d';
    if (h > 0) return m > 0 ? '${h}h ${m.toString().padLeft(2, '0')}m' : '${h}h';
    if (m > 0) return s > 0 ? '${m}m ${s.toString().padLeft(2, '0')}s' : '${m}m';
    return '${s}s';
  }

  static String _truncate(dynamic v, int max) {
    final s = v == null ? '' : v.toString();
    if (s.length <= max) return s;
    return '${s.substring(0, max).trimRight()}…';
  }

  static String _pluralize(dynamic v, List<String> args) {
    // Forgiving: a List/Map counts by its length, so "$state.items | pluralize"
    // works whether you pass a count or the collection itself.
    final n = v is List
        ? v.length
        : v is Map
            ? v.length
            : (_num(v)?.round() ?? 0);
    final singular = args.isNotEmpty ? args[0] : 'item';
    var plural = args.length > 1 ? args[1] : '${singular}s';
    // The sentence after the word belongs to both forms (eighteenth walk,
    // Journey 77): "$state.low | pluralize:item:items nobody has claimed yet"
    // reads its tail as part of the plural, and one item painted just
    // "1 item".
    var tail = '';
    final space = plural.indexOf(' ');
    if (space > 0 && !singular.contains(' ')) {
      tail = plural.substring(space);
      plural = plural.substring(0, space);
    }
    return '$n ${n == 1 ? singular : plural}$tail';
  }

  static String _capitalize(dynamic v) {
    final s = v == null ? '' : v.toString();
    if (s.isEmpty) return s;
    return s[0].toUpperCase() + s.substring(1);
  }

  static DateTime? _parse(dynamic v) {
    if (v is DateTime) return v.isUtc ? v.toLocal() : v;
    if (v is num) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
    if (v is String && v.isNotEmpty) {
      final d = DateTime.tryParse(v);
      // Display formatters (date:*, relative_time, daysUntil) render the
      // VIEWER's wall clock — a UTC instant shown as tomorrow's date is a bug
      // report. Date-only strings already parse as local midnight.
      return d != null && d.isUtc ? d.toLocal() : d;
    }
    return null;
  }

  static String _date(dynamic v, String style) {
    if (style == 'time' && v is String) {
      final clock = _clockOf(v);
      if (clock != null) return clock;
    }
    final d = _parse(v);
    if (d == null) return v == null ? '' : v.toString();
    try {
      final loc = Intl.defaultLocale;
      switch (style) {
        case 'short':
          return DateFormat.yMd(loc).format(d);
        case 'time':
          // Locale-correct clock: 12-hour "3:15 PM" for en, 24-hour "15:15" for
          // most of the world — a meaningful fix for international users.
          return DateFormat.jm(loc).format(d);
        // WHICH DAY, not which date. A rota, a duty roster or a repeating slot
        // asks "who has Thursday" and the only answer the menu could give was
        // "Sep 10, 2026" — the reader then does the conversion in their head,
        // every row, every week.
        case 'weekday':
          return DateFormat.EEEE(loc).format(d);
        case 'weekday_date':
          return DateFormat.MMMEd(loc).format(d);
        case 'long':
        case 'medium':
        default:
          return DateFormat.yMMMd(loc).format(d);
      }
    } catch (_) {
      return '${d.month}/${d.day}/${d.year}';
    }
  }

  /// WALK 2026-10-09 F02: A CLOCK, OR NOTHING. A bare "2026-10-24" has no
  /// time in it, so formatting it as one drew "12 AM" beside a workshop that
  /// starts at 4 – '' here, and a row with nothing true to say is not drawn.
  /// The event's own start is "16:00", which DateTime cannot parse: it came
  /// out raw on every page that bound it. Null for anything else (an instant
  /// formats as it always did).
  static String? _clockOf(String v) {
    final s = v.trim();
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) return '';
    final hm = RegExp(r'^(\d{1,2}):(\d{2})(?::\d{2})?$').firstMatch(s);
    if (hm == null) return null;
    final h = int.parse(hm.group(1)!);
    final m = int.parse(hm.group(2)!);
    if (h > 23 || m > 59) return s;
    try {
      return DateFormat.jm(Intl.defaultLocale).format(DateTime(2000, 1, 1, h, m));
    } catch (_) {
      return s;
    }
  }

  static String _relative(dynamic v) {
    final d = _parse(v);
    if (d == null) return v == null ? '' : v.toString();
    // Server clock, not device clock: the stamps this formats are almost
    // always server-written ("$now"), and a device clock a few seconds
    // behind renders a just-created row as "in 5 seconds".
    final now = serverNow();
    final diff = now.difference(d);
    final future = diff.isNegative;
    final s = diff.abs();
    String phrase;
    if (s.inSeconds < 45) {
      phrase = 'just now';
      return phrase;
    } else if (s.inMinutes < 60) {
      phrase = '${s.inMinutes} min';
    } else if (s.inHours < 24) {
      phrase = '${s.inHours} hr';
    } else if (s.inDays < 7) {
      phrase = '${s.inDays} day${s.inDays == 1 ? '' : 's'}';
    } else if (s.inDays < 30) {
      phrase = '${(s.inDays / 7).floor()} wk';
    } else if (s.inDays < 365) {
      phrase = '${(s.inDays / 30).floor()} mo';
    } else {
      phrase = '${(s.inDays / 365).floor()} yr';
    }
    return future ? 'in $phrase' : '$phrase ago';
  }

  /// Whole-day delta from now to [v] (positive = future). Used by Countdown.
  /// [at] is the moment to count from – a panel's own (renderer_clock.dart);
  /// the device clock when absent.
  static int daysUntil(dynamic v, [DateTime? at]) {
    final d = _parse(v);
    if (d == null) return 0;
    final now = at ?? DateTime.now();
    final a = DateTime(now.year, now.month, now.day);
    final b = DateTime(d.year, d.month, d.day);
    return b.difference(a).inDays;
  }
}