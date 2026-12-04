part of '../ast_renderer.dart';

// Quiz, calculator, pay button, spin wheel, game mechanics.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

extension _QuizPayGameBuilders on _RenderNode {

  int _quizScore(List<Map> items) {
    var s = 0;
    for (var qi = 0; qi < items.length; qi++) {
      final q = items[qi];
      final qText = StateResolver.resolveString(q['q'] ?? q['question'], state);
      final opts = (q['options'] as List?)?.whereType<Map>().toList() ?? [];
      final sel = ephemeral.get<int>('$path#q${qi}_${qText.hashCode}', -1);
      if (sel >= 0 && sel < opts.length && _RenderNode._optCorrect(opts[sel])) s++;
    }
    return s;
  }

  Widget _quiz(BuildContext context) {
    final tok = t(context);
    final items = StateResolver.resolveList(
      node['data_source'],
      state,
    ).whereType<Map>().toList();
    if (items.isEmpty) return const SizedBox.shrink();

    final bind = node['bind'] as String?;
    final normalizedBind = bind != null
        ? StateResolver.normalizeBind(bind)
        : null;

    final score = _quizScore(items);

    final cards = <Widget>[
      Container(
        margin: EdgeInsets.only(bottom: tok.space('normal')),
        padding: tok.pad('relaxed'),
        decoration: BoxDecoration(
          color: tok.accentSoft,
          borderRadius: tok.brFor('card'),
        ),
        // RENDER-PLAN: label left, score right; the score drops under the
        // label when both do not fit.
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('Your score', style: tok.headingStyle('h4')),
            Text(
              '$score / ${items.length}',
              style: tok.headingStyle('h3', color: tok.accentStrong),
            ),
          ],
        ),
      ),
    ];

    for (var qi = 0; qi < items.length; qi++) {
      final q = items[qi];
      final qText = StateResolver.resolveString(q['q'] ?? q['question'], state);
      final options = (q['options'] as List?)?.whereType<Map>().toList() ?? [];
      final explanation = StateResolver.resolveString(q['explanation'], state);
      // Key the answer by question CONTENT so regenerating the quiz resets it.
      final selKey = '$path#q${qi}_${qText.hashCode}';
      final selected = ephemeral.get<int>(selKey, -1);
      final answered = selected >= 0;

      final optWidgets = <Widget>[];
      for (var oi = 0; oi < options.length; oi++) {
        final opt = options[oi];
        final optText = StateResolver.resolveString(
          opt['text'] ?? opt['label'],
          state,
        );
        final correct = _RenderNode._optCorrect(opt);
        Color? bg;
        Color border = tok.border;
        IconData? trailing;
        if (answered) {
          if (correct) {
            bg = tok.toneSoft('success');
            border = tok.toneColor('success');
            trailing = Icons.check_circle;
          } else if (oi == selected) {
            bg = tok.toneSoft('danger');
            border = tok.toneColor('danger');
            trailing = Icons.cancel;
          }
        }
        optWidgets.add(
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('tight')),
            child: InkWell(
              onTap: answered
                  ? null
                  : () {
                      ephemeral.set(selKey, oi);
                      if (normalizedBind != null) {
                        onAction?.call('__input_update__', {
                          'bind': normalizedBind,
                          'value': _quizScore(items),
                        });
                      }
                    },
              borderRadius: tok.brFor('control'),
              child: Container(
                width: double.infinity,
                padding: tok.pad('snug'),
                decoration: BoxDecoration(
                  color: bg,
                  border: Border.all(color: border),
                  borderRadius: tok.brFor('control'),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        optText,
                        style: tok.bodyStyle(
                          'md',
                          color: answered ? border : tok.text,
                        ),
                      ),
                    ),
                    if (trailing != null)
                      Icon(trailing, size: 18, color: border),
                  ],
                ),
              ),
            ),
          ),
        );
      }

      cards.add(
        Container(
          margin: EdgeInsets.only(bottom: tok.space('normal')),
          padding: tok.pad('relaxed'),
          decoration: BoxDecoration(
            color: tok.surface,
            border: Border.all(color: tok.hairline),
            borderRadius: tok.brFor('card'),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Question ${qi + 1}',
                style: tok.headingStyle('overline', color: tok.textMuted),
              ),
              SizedBox(height: tok.space('xtight')),
              Text(qText, style: tok.bodyStyle('lg', weight: 'semibold')),
              SizedBox(height: tok.space('snug')),
              ...optWidgets,
              if (answered && explanation.isNotEmpty) ...[
                SizedBox(height: tok.space('xtight')),
                Container(
                  width: double.infinity,
                  padding: tok.pad('snug'),
                  decoration: BoxDecoration(
                    color: tok.surfaceInset,
                    borderRadius: tok.brFor('control'),
                  ),
                  child: Text(
                    explanation,
                    style: tok.bodyStyle('sm', color: tok.textMuted),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: cards,
    );
  }

  // ==========================================================================
  // CALCULATOR — a complete, self-contained calculator as ONE node. The whole
  // keypad state machine (entry, chained operators, repeat-equals, decimal
  // guard, sign, percent, clear, divide-by-zero) is renderer-owned EPHEMERAL
  // state: nothing in the AST reads intermediate keystrokes, no action wiring,
  // no per-keypress round-trip. The one observable output — the current
  // numeric value — is exposed via an optional "bind" (a $local key, like any
  // input), so apps CAN use the result (tip splitter, invoice form) without
  // the AST ever seeing the machinery.
  //   {"type":"Calculator"}                      // standalone calculator
  //   {"type":"Calculator","bind":"$local.amt"}  // result observable at $local.amt
  // ==========================================================================

  Widget _calculator(BuildContext context) {
    final tok = t(context);

    final disp = ephemeral.get<String>('$path#disp', '0');
    final acc = ephemeral.get<double>('$path#acc', 0);
    final op = ephemeral.get<String>('$path#op', '');
    final waiting = ephemeral.get<bool>('$path#wait', false);
    final lastOp = ephemeral.get<String>('$path#lastOp', '');
    final lastArg = ephemeral.get<double>('$path#lastArg', 0);

    final bind = node['bind'] as String?;
    final normalizedBind = bind != null
        ? StateResolver.normalizeBind(bind)
        : null;

    void put(String d, double a, String o, bool w, String lo, double la) {
      // Batch the six fields; EphemeralStore de-dups identical writes, and the
      // shared AnimatedBuilder coalesces the rebuild.
      ephemeral.set('$path#disp', d);
      ephemeral.set('$path#acc', a);
      ephemeral.set('$path#op', o);
      ephemeral.set('$path#wait', w);
      ephemeral.set('$path#lastOp', lo);
      ephemeral.set('$path#lastArg', la);
      if (normalizedBind != null) {
        final v = double.tryParse(d);
        onAction?.call('__input_update__', {
          'bind': normalizedBind,
          'value': v == null ? 0 : (v == v.roundToDouble() ? v.round() : v),
        });
      }
    }

    double value() => double.tryParse(disp) ?? 0;
    bool isError() => disp == 'Error';

    String fmt(double v) {
      if (v.isNaN || v.isInfinite) return 'Error';
      var s = v.toStringAsPrecision(12);
      if (s.contains('.') && !s.contains('e') && !s.contains('E')) {
        s = s.replaceAll(RegExp(r'0+$'), '');
        if (s.endsWith('.')) s = s.substring(0, s.length - 1);
      }
      return s;
    }

    double? apply(double a, String o, double b) {
      switch (o) {
        case '+':
          return a + b;
        case '−':
          return a - b;
        case '×':
          return a * b;
        case '÷':
          return b == 0 ? null : a / b;
      }
      return b;
    }

    void clearAll() => put('0', 0, '', false, '', 0);

    void digit(String d) {
      if (isError()) {
        put(d, 0, '', false, '', 0);
        return;
      }
      if (waiting) {
        put(d, acc, op, false, lastOp, lastArg);
        return;
      }
      if (disp.replaceAll(RegExp(r'[-.]'), '').length >= 15) return;
      final next = (disp == '0') ? d : '$disp$d';
      put(next, acc, op, false, lastOp, lastArg);
    }

    void decimal() {
      if (isError() || waiting) {
        put(
          '0.',
          isError() ? 0 : acc,
          isError() ? '' : op,
          false,
          isError() ? '' : lastOp,
          isError() ? 0 : lastArg,
        );
        return;
      }
      if (disp.contains('.')) return;
      put('$disp.', acc, op, false, lastOp, lastArg);
    }

    void operator(String o) {
      if (isError()) return;
      // Chained entry (2 + 3 +): evaluate the pending operation first so the
      // display carries the running result — the classic hand-built-AST bug.
      if (op.isNotEmpty && !waiting) {
        final r = apply(acc, op, value());
        if (r == null) {
          put('Error', 0, '', true, '', 0);
          return;
        }
        put(fmt(r), r, o, true, '', 0);
        return;
      }
      put(disp, value(), o, true, '', 0);
    }

    void equals() {
      if (isError()) return;
      if (op.isNotEmpty) {
        final arg = value();
        final r = apply(acc, op, arg);
        if (r == null) {
          put('Error', 0, '', true, '', 0);
          return;
        }
        // Remember op+arg so "=" again repeats it (5 + 3 = = -> 11).
        put(fmt(r), 0, '', true, op, arg);
        return;
      }
      if (lastOp.isNotEmpty) {
        final r = apply(value(), lastOp, lastArg);
        if (r == null) {
          put('Error', 0, '', true, '', 0);
          return;
        }
        put(fmt(r), 0, '', true, lastOp, lastArg);
      }
    }

    void percent() {
      if (isError()) return;
      put(fmt(value() / 100), acc, op, false, lastOp, lastArg);
    }

    void sign() {
      if (isError() || disp == '0') return;
      final next = disp.startsWith('-') ? disp.substring(1) : '-$disp';
      put(next, acc, op, waiting, lastOp, lastArg);
    }

    Widget calcKey(
      String label, {
      required VoidCallback onTap,
      int flex = 1,
      String kind = 'digit', // digit | fn | op | equals
      bool active = false,
    }) {
      Color bg;
      Color fg;
      Border? border;
      switch (kind) {
        case 'op':
          bg = active ? tok.surface : tok.accentSoft;
          fg = tok.accentStrong;
          border = active
              ? Border.all(color: tok.accentStrong, width: 1.5)
              : null;
          break;
        case 'equals':
          bg = tok.accentStrong;
          fg = tok.onAccent;
          break;
        case 'fn':
          bg = tok.surfaceInset;
          fg = tok.text;
          break;
        default:
          bg = tok.surface;
          fg = tok.textStrong;
          border = Border.all(color: tok.hairline);
      }
      return Expanded(
        flex: flex,
        child: Padding(
          padding: EdgeInsets.all(tok.space('xtight') / 2),
          child: Material(
            color: bg,
            borderRadius: tok.brFor('control'),
            child: InkWell(
              onTap: onTap,
              borderRadius: tok.brFor('control'),
              child: Container(
                height: 56,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  border: border,
                  borderRadius: tok.brFor('control'),
                ),
                child: Text(
                  label,
                  style: tok.bodyStyle('lg', weight: 'semibold', color: fg),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget row(List<Widget> keys) => Row(children: keys);

    final pendingOpVisible = op.isNotEmpty && waiting;

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Container(
          padding: tok.pad('snug'),
          decoration: BoxDecoration(
            color: tok.surface,
            border: Border.all(color: tok.hairline),
            borderRadius: tok.brFor('card'),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Display: right-aligned, scales down rather than clipping.
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: tok.space('snug'),
                  vertical: tok.space('normal'),
                ),
                alignment: Alignment.centerRight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    disp,
                    maxLines: 1,
                    style: tok.headingStyle(
                      'display2',
                      color: isError()
                          ? tok.toneInk('danger')
                          : tok.textStrong,
                    ),
                  ),
                ),
              ),
              row([
                calcKey('C', kind: 'fn', onTap: clearAll),
                calcKey('±', kind: 'fn', onTap: sign),
                calcKey('%', kind: 'fn', onTap: percent),
                calcKey(
                  '÷',
                  kind: 'op',
                  active: pendingOpVisible && op == '÷',
                  onTap: () => operator('÷'),
                ),
              ]),
              row([
                for (final d in ['7', '8', '9'])
                  calcKey(d, onTap: () => digit(d)),
                calcKey(
                  '×',
                  kind: 'op',
                  active: pendingOpVisible && op == '×',
                  onTap: () => operator('×'),
                ),
              ]),
              row([
                for (final d in ['4', '5', '6'])
                  calcKey(d, onTap: () => digit(d)),
                calcKey(
                  '−',
                  kind: 'op',
                  active: pendingOpVisible && op == '−',
                  onTap: () => operator('−'),
                ),
              ]),
              row([
                for (final d in ['1', '2', '3'])
                  calcKey(d, onTap: () => digit(d)),
                calcKey(
                  '+',
                  kind: 'op',
                  active: pendingOpVisible && op == '+',
                  onTap: () => operator('+'),
                ),
              ]),
              row([
                calcKey('0', flex: 2, onTap: () => digit('0')),
                calcKey('.', onTap: decimal),
                calcKey('=', kind: 'equals', onTap: equals),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  // ==========================================================================
  // PAYBUTTON — Phase-0 payments: money flows owner↔customer directly through
  // the OWNER's own payment link (Venmo / PayPal.me / Cash App / a Stripe
  // payment page); the platform never touches funds.
  //   • "link" binds the owner's URL (default "$state.payment_link").
  //   • UNCONFIGURED: the OWNER sees an inline set-up card (saved via the
  //     owner-gated __owner_field_update__ channel — server enforces owner);
  //     everyone else sees NOTHING (no dead buttons for customers).
  //   • CONFIGURED: a pay CTA. Amount (and note, where the provider's URL
  //     format supports it) rides into the link — PayPal.me/Cash App take
  //     /amount, Venmo takes ?amount&note, Stripe payment links get the note
  //     as client_reference_id. Unknown providers open as-is with the amount
  //     + reference shown beside the button for the customer to copy.
  //   {"type":"PayButton","amount":"$item.total","note":"Order #$item.id"}
  // Reconciliation is MANUAL by design (Phase 0): the owner flips the
  // record's "paid" flag after checking their payment app.
  // ==========================================================================

  // The owner's first available PLATFORM payment handle as a pay URL. Mirrors
  // SocialRow's provider URLs (paypal is payment-only, so it's added here). This
  // is what lets a Venmo/Cash App/PayPal configured ONCE in profile settings flow
  // into every app's PayButton — no per-app link paste.
  String? _ownerPaymentUrl() {
    final owner = _ownerSocials();
    for (final field in const ['venmo', 'cashapp', 'paypal']) {
      final h = owner[field];
      if (h is String && h.trim().isNotEmpty) {
        final e = Uri.encodeComponent(h.trim());
        switch (field) {
          case 'venmo':
            return 'https://venmo.com/$e';
          case 'cashapp':
            return 'https://cash.app/\$$e';
          case 'paypal':
            return 'https://paypal.me/$e';
        }
      }
    }
    return null;
  }

  Widget _payButton(BuildContext context) {
    final tok = t(context);
    final linkExpr = (node['link'] as String?) ?? r'$state.payment_link';
    var link = StateResolver.resolveString(linkExpr, state).trim();
    final isOwner = _hostViewer(state);

    // UX-AUDIT-9 H2 — NOBODY PAYS FOR A CALLED-OFF EVENT. The tap below is
    // `openExternalUrl`: it opens the host's own Venmo or PayPal from the
    // device and never reaches the server, so no server gate can stop it and
    // this line is the whole of the protection. A page that takes money for
    // an event it is simultaneously announcing as cancelled is the worst
    // state this product can reach.
    //
    // Drawn as nothing rather than as a refusal: the called-off banner is
    // already at the top of the page saying why, and repeating it under every
    // priced block would be the same sentence three times. The host still
    // sees the button — they may be settling up or putting the event back on.
    if (_calledOffForViewer(state)) return const SizedBox.shrink();

    // PROFILE-PRIMITIVE FALLBACK: if the app carries no link of its own, pay the
    // OWNER through the handle they configured in their PLATFORM PROFILE
    // ($profile.owner.venmo / cashapp / paypal). That value already flows into
    // every app, so nobody re-pastes a link per app. An app-level link — a filled
    // $state.payment_link, or an explicit "link" prop — still wins when present.
    if (link.isEmpty) {
      final fromProfile = _ownerPaymentUrl();
      if (fromProfile != null) link = fromProfile;
    }

    // The $state key the setup card writes (top-level keys only — matches
    // what __owner_field_update__ supports).
    String? ownerKey;
    if (linkExpr.startsWith(r'$state.') &&
        !linkExpr.substring(7).contains('.')) {
      ownerKey = linkExpr.substring(7);
    }

    if (link.isEmpty) {
      if (!isOwner || ownerKey == null) return const SizedBox.shrink();
      return _paySetupCard(context, tok, ownerKey);
    }

    final amountRaw = StateResolver.resolve(node['amount'], state);
    final amount = amountRaw is num
        ? amountRaw
        : num.tryParse(
            '${amountRaw ?? ''}'.replaceAll(RegExp(r'[^0-9.\-]'), ''),
          );
    final note = StateResolver.resolveString(node['note'], state).trim();
    // A DECLARED currency may be a binding - the page's own key, or
    // "$context.event.currency" - and used to be read raw, so a bound one
    // printed the path itself as the symbol. With NOTHING declared this is the
    // EVENT's own money, the same default the bare "| currency" pipe takes: a
    // PayButton on a London event must not print dollars because nobody typed
    // a code. The viewer's own currency is deliberately NOT the fallback here
    // - a price is the organizer's fact, not a formatting preference.
    final declaredCurrency = StateResolver.resolveString(node['currency'], state).trim();
    final currency =
        (declaredCurrency.isNotEmpty ? declaredCurrency : (Formatters.eventCurrency ?? 'USD'))
            .toUpperCase();
    // ONE symbol table, in Formatters (this file used to keep a second copy).
    // The "CODE " fallback stays: a code nobody has a glyph for reads as
    // "BWP 40" rather than as a bare number.
    final glyph = Formatters.symbolFor(currency);
    final symbol = glyph.isEmpty ? '$currency ' : glyph;
    final amountText = amount == null
        ? ''
        : '$symbol${amount == amount.roundToDouble() ? amount.round() : amount.toStringAsFixed(2)}';

    final built = _buildPaymentUrl(link, amount, note);
    final label = StateResolver.resolveString(node['label'], state);
    final buttonText = [
      label.isEmpty ? 'Pay' : label,
      if (amountText.isNotEmpty) amountText,
    ].join(' ');

    final button = FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: tok.accent,
        foregroundColor: tok.onAccent,
        minimumSize: node['full_width'] == true
            ? const Size.fromHeight(46)
            : null,
      ),
      onPressed: () => openExternalUrl(built.url),
      icon: const Icon(Icons.payments_outlined, size: 18),
      label: Text(buttonText),
    );

    // Reconciliation caption: whatever could NOT ride into the link (the
    // reference always, the amount on providers that don't take one) is shown
    // so the customer can include it — that's what lets the owner match the
    // payment to the order.
    final captionBits = <String>[
      if (amountText.isNotEmpty && !built.amountEmbedded) 'Send $amountText',
      if (note.isNotEmpty && !built.noteEmbedded) 'Reference: $note',
    ];
    final caption = captionBits.isEmpty
        ? null
        : Text(captionBits.join(' · '), style: tok.bodyStyle('xs', color: tok.textMuted));

    // COMPONENT-CONTRACT-PLAN §5: the button's look – the button (the
    // default), a small card, or a quiet line of words. The same link, the
    // same amount and the same reference in every look.
    switch (partPreset(node)) {
      case 'link':
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: () => openExternalUrl(built.url),
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: tok.space('xtight')),
                child: Text(
                  '$buttonText →',
                  style: tok.bodyStyle('md', weight: 'semibold', color: tok.accentInk).copyWith(decoration: TextDecoration.underline),
                ),
              ),
            ),
            if (caption != null) caption,
          ],
        );
      case 'card':
        return Container(
          padding: tok.pad('relaxed'),
          decoration: BoxDecoration(
            color: tok.surface,
            borderRadius: tok.brFor('card'),
            border: Border.all(color: tok.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (amountText.isNotEmpty) Text(amountText, style: tok.statValueStyle(size: 34)),
              if (label.isNotEmpty) Text(label, style: tok.bodyStyle('sm', color: tok.textMuted)),
              SizedBox(height: tok.space('snug')),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: tok.accent,
                  foregroundColor: tok.onAccent,
                  minimumSize: const Size.fromHeight(44),
                ),
                onPressed: () => openExternalUrl(built.url),
                icon: const Icon(Icons.payments_outlined, size: 18),
                label: Text(label.isEmpty ? 'Pay' : label),
              ),
              if (caption != null) ...[SizedBox(height: tok.space('xtight')), caption],
            ],
          ),
        );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: node['full_width'] == true
          ? CrossAxisAlignment.stretch
          : CrossAxisAlignment.start,
      children: [
        button,
        if (captionBits.isNotEmpty) ...[
          SizedBox(height: tok.space('xtight')),
          Text(
            captionBits.join(' · '),
            style: tok.bodyStyle('xs', color: tok.textMuted),
          ),
        ],
      ],
    );
  }

  /// Provider-aware URL construction. Pure; unknown providers pass through.
  ({String url, bool amountEmbedded, bool noteEmbedded}) _buildPaymentUrl(
    String link,
    num? amount,
    String note,
  ) {
    var raw = link;
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      raw = 'https://$raw';
    }
    final uri = Uri.tryParse(raw);
    if (uri == null)
      return (url: raw, amountEmbedded: false, noteEmbedded: false);
    final host = uri.host.toLowerCase();
    final amt = amount == null ? null : amount.toStringAsFixed(2);

    // PayPal.me and Cash App take the amount as a trailing path segment.
    if (host.endsWith('paypal.me') || host.endsWith('cash.app')) {
      if (amt == null)
        return (url: raw, amountEmbedded: false, noteEmbedded: false);
      final base = raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
      return (url: '$base/$amt', amountEmbedded: true, noteEmbedded: false);
    }

    // Venmo profile links take amount + note as query params.
    if (host.endsWith('venmo.com')) {
      final qp = Map<String, String>.from(uri.queryParameters);
      qp['txn'] = 'pay';
      if (amt != null) qp['amount'] = amt;
      if (note.isNotEmpty) qp['note'] = note;
      return (
        url: uri.replace(queryParameters: qp).toString(),
        amountEmbedded: amt != null,
        noteEmbedded: note.isNotEmpty,
      );
    }

    // Stripe payment links: amount is fixed by the link, but the reference can
    // ride along for the owner's dashboard.
    if (host.endsWith('buy.stripe.com') && note.isNotEmpty) {
      final ref = note.replaceAll(RegExp(r'[^a-zA-Z0-9 _\-#]'), '');
      final qp = Map<String, String>.from(uri.queryParameters);
      qp['client_reference_id'] = ref.substring(
        0,
        ref.length > 200 ? 200 : ref.length,
      );
      return (
        url: uri.replace(queryParameters: qp).toString(),
        amountEmbedded: false,
        noteEmbedded: true,
      );
    }

    return (url: raw, amountEmbedded: false, noteEmbedded: false);
  }

  /// Owner-only inline setup: paste a payment link once, saved to the bound
  /// $state key through the owner-gated channel. Customers never see this.
  Widget _paySetupCard(
    BuildContext context,
    DesignTokens tok,
    String ownerKey,
  ) {
    return Container(
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.payments_outlined, size: 20, color: tok.accentInk),
              SizedBox(width: tok.space('tight')),
              // RENDER-PLAN: the heading wraps rather than running off the card.
              Expanded(
                child: Text(
                  'Set up payments',
                  style: tok.bodyStyle('md', weight: 'semibold'),
                ),
              ),
            ],
          ),
          SizedBox(height: tok.space('xtight')),
          Text(
            'Paste your Venmo, PayPal.me, Cash App, or payment-page link. '
            'Customers pay you directly – only you see this card until '
            "it's set up.",
            style: tok.bodyStyle('sm', color: tok.textMuted),
          ),
          SizedBox(height: tok.space('snug')),
          OutlinedButton(
            onPressed: () {
              showDialog<void>(
                context: context,
                useRootNavigator: _ModalScope.useRootNavigator(context),
                builder: (_) => _PayLinkSetupDialog(
                  tok: tok,
                  onSave: (url) => onAction?.call('__owner_field_update__', {
                    'key': ownerKey,
                    'value': url,
                  }),
                ),
              );
            },
            child: const Text('Add payment link'),
          ),
        ],
      ),
    );
  }

  // ==========================================================================
  // SPINWHEEL — an animated decision wheel as ONE node. The spin (animation,
  // easing, where it lands) is renderer-owned ephemeral state; the only
  // observable output is the landed option, delivered via "action_id" (fired
  // with the option's value) and/or "bind" (written to a $local key). The
  // client-side sibling of the server's pick_winner.
  //   {"type":"SpinWheel","options":["Pizza","Sushi","Tacos"],"action_id":"picked"}
  //   {"type":"SpinWheel","options_source":"$state.chores","bind":"$local.chosen"}
  // Options: a list of strings, or maps read as label/name/title (+ optional
  // value). Needs at least 2 options to render.
  // ==========================================================================
  Widget _spinWheel(BuildContext context) {
    final tok = t(context);
    final raw = node['options'] is List
        ? (node['options'] as List)
        : StateResolver.resolveList(node['options_source'], state);

    final labels = <String>[];
    final vals = <String>[];
    for (final o in raw) {
      if (o is Map) {
        final l = StateResolver.resolveString(
          o['label'] ?? o['name'] ?? o['title'] ?? o['value'],
          state,
        );
        if (l.isEmpty) continue;
        labels.add(l);
        vals.add(
          StateResolver.resolveString(o['value'], state).isNotEmpty
              ? StateResolver.resolveString(o['value'], state)
              : l,
        );
      } else {
        final l = StateResolver.resolveString(o, state);
        if (l.isEmpty) continue;
        labels.add(l);
        vals.add(l);
      }
    }
    if (labels.length < 2) {
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }

    final actionId = node['action_id'] as String?;
    final bind = node['bind'] as String?;
    final normalizedBind = bind != null
        ? StateResolver.normalizeBind(bind)
        : null;
    final size = (_optDouble(node['size']) ?? 260).clamp(160.0, 420.0);
    final buttonLabel = StateResolver.resolveString(
      node['button_label'],
      state,
    );

    void emitResult(int i) {
      if (normalizedBind != null) {
        onAction?.call('__input_update__', {
          'bind': normalizedBind,
          'value': vals[i],
        });
      }
      if (actionId != null) onAction?.call(actionId, vals[i]);
    }

    // variant:"bottle" — same contract (options in, landed value out via the
    // scalar payload), different theatre: the options sit in a circle and a
    // bottle spins in the middle, landing pointed at one of them. Spin-the-
    // bottle, "who goes next", truth-or-dare. Everything the AST can observe
    // is identical between the two variants; the spin itself is renderer
    // theatre, exactly like the wheel's.
    if ((node['variant'] as String?) == 'bottle') {
      return _SpinBottleView(
        // Re-key on the option set so a roster change resets the bottle cleanly.
        key: ValueKey('$path#wheel#bottle#${labels.join("|")}'),
        tok: tok,
        labels: labels,
        size: size.toDouble(),
        buttonLabel: buttonLabel.isEmpty ? 'Spin' : buttonLabel,
        onResult: emitResult,
      );
    }

    return _SpinWheelView(
      // Re-key on the option set so a data change resets the wheel cleanly.
      key: ValueKey('$path#wheel#${labels.join("|")}'),
      tok: tok,
      labels: labels,
      size: size.toDouble(),
      buttonLabel: buttonLabel.isEmpty ? 'Spin' : buttonLabel,
      onResult: emitResult,
    );
  }

  // ==========================================================================
  // GAME MECHANICS — renderer-owned engines (Quiz/Calculator precedent). The
  // whole game state machine (boards, decks, guesses, animation theatre) is
  // EPHEMERAL: path-keyed, per-client, unaddressable from the AST, gone when
  // the app closes — and that is correct, because none of it is shared fact.
  // ONLY outcomes cross the boundary: `action_id` fires ONCE per round/draw/
  // roll with a pinned payload (PayloadContractValidator), and an optional
  // `bind` mirrors the one headline value via __input_update__, like any
  // input. One rule repeats through this section: build stays PURE. Anything
  // random that a first paint needs (starter tiles, shuffle orders) is DERIVED
  // from a (path, content, round) seed instead of being written to the store —
  // an ephemeral.set during build would notifyListeners mid-frame.
  // ==========================================================================

  // Shared ghost affordance for the games' restart/reset controls — a quiet
  // text button on purpose: restart is secondary and must never compete with
  // the game surface itself.
  Widget _gameGhostButton(
    DesignTokens tok, {
    required IconData icon,
    required String label,
    VoidCallback? onTap,
  }) {
    return TextButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 18, color: tok.accentInk),
      label: Text(
        label,
        style: tok.bodyStyle('sm', weight: 'semibold', color: tok.accentInk),
      ),
    );
  }

  // Compact stat chip (Score / Best / Moves…) shared by the game headers.
  Widget _gameStatChip(DesignTokens tok, String label, String value) {
    return Container(
      padding: tok.padSymmetric(v: 'tight', h: 'snug'),
      decoration: BoxDecoration(
        color: tok.surfaceAlt,
        borderRadius: tok.brFor('control'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: tok.headingStyle('overline', color: tok.textMuted),
          ),
          Text(value, style: tok.bodyStyle('md', weight: 'bold')),
        ],
      ),
    );
  }

  // Seeded shuffle shared by MemoryGrid and CardDeck. Deriving the order from
  // a seed (instead of storing a list) keeps build pure — see the section
  // header for why.
  List<int> _shuffledIndices(int length, int seed) {
    final idx = List<int>.generate(length, (i) => i);
    idx.shuffle(math.Random(seed));
    return idx;
  }

  // SLIDEMERGEGRID — the 2048 mechanic as ONE node. Board/score/game-over live
  // in ephemeral; the contract is one action fire on first win and one on game
  // over with {score, highest, moves, won}, plus bind mirroring the score.
  //   {"type":"SlideMergeGrid","size":4,"win_value":2048,
  //    "action_id":"game_done","bind":"$local.score"}
  Widget _slideMergeGrid(BuildContext context) {
    final tok = t(context);
    final editing = EditScope.of(context);
    final noAnim = editing || MediaQuery.of(context).disableAnimations;
    final n = (_optInt(node['size']) ?? 4).clamp(3, 6);
    final winValue = (_optInt(node['win_value']) ?? 2048).clamp(8, 1 << 20);
    final title = StateResolver.resolveString(node['title'], state);
    final actionId = node['action_id'] as String?;
    final bind = node['bind'] as String?;
    final normalizedBind = bind != null
        ? StateResolver.normalizeBind(bind)
        : null;

    final boardKey = '$path#smg_board';
    final round = ephemeral.get<int>('$path#smg_round', 0);
    // Starter board is DERIVED from a (path, round) seed, not stored: New Game
    // just bumps the round; every later mutation happens in a gesture handler
    // where an ephemeral write is safe.
    var board = ephemeral.get<List<int>>(boardKey, const <int>[]);
    if (board.length != n * n) {
      // Also covers a live `size` prop edit: a stale board of the wrong length
      // is unreadable, so it resets rather than crashes.
      board = _smgInitBoard(n, path.hashCode ^ round);
    }
    final score = ephemeral.get<int>('$path#smg_score', 0);
    final best = ephemeral.get<int>('$path#smg_best', 0);
    final moves = ephemeral.get<int>('$path#smg_moves', 0);
    final over = ephemeral.get<bool>('$path#smg_over', false);
    final won = ephemeral.get<bool>('$path#smg_won', false);

    void move(int dir) {
      // 0=left 1=right 2=up 3=down. A finished board is frozen — this early
      // return is also what makes the game-over fire below once-only.
      if (over) return;
      final b = List<int>.from(board);
      final gained = <int>[];
      var changed = false;
      for (var i = 0; i < n; i++) {
        final idx = <int>[];
        for (var j = 0; j < n; j++) {
          if (dir == 0) idx.add(i * n + j);
          if (dir == 1) idx.add(i * n + (n - 1 - j));
          if (dir == 2) idx.add(j * n + i);
          if (dir == 3) idx.add((n - 1 - j) * n + i);
        }
        final slid = _smgSlideLine([for (final k in idx) b[k]], gained);
        for (var j = 0; j < n; j++) {
          if (b[idx[j]] != slid[j]) changed = true;
          b[idx[j]] = slid[j];
        }
      }
      // A swipe that moves nothing spawns nothing — otherwise mashing a dead
      // direction would quietly fill the board.
      if (!changed) return;
      final empties = [
        for (var k = 0; k < b.length; k++)
          if (b[k] == 0) k,
      ];
      final rnd = math.Random();
      if (empties.isNotEmpty) {
        b[empties[rnd.nextInt(empties.length)]] = rnd.nextInt(10) == 0 ? 4 : 2;
      }
      final newScore = score + gained.fold<int>(0, (a, v) => a + v);
      final newMoves = moves + 1;
      final highest = b.fold<int>(0, math.max);
      ephemeral.set(boardKey, b);
      ephemeral.set('$path#smg_score', newScore);
      ephemeral.set('$path#smg_moves', newMoves);
      if (newScore > best) ephemeral.set('$path#smg_best', newScore);
      if (normalizedBind != null) {
        onAction?.call('__input_update__', {
          'bind': normalizedBind,
          'value': newScore,
        });
      }
      // The win fires exactly once per round — `#smg_won` doubles as the
      // fired-guard — and afterwards the board simply keeps going.
      if (!won && highest >= winValue) {
        ephemeral.set('$path#smg_won', true);
        if (actionId != null) {
          onAction?.call(actionId, {
            'score': newScore,
            'highest': highest,
            'moves': newMoves,
            'won': true,
          });
        }
      }
      if (!b.contains(0) && _smgDead(b, n)) {
        ephemeral.set('$path#smg_over', true);
        if (actionId != null) {
          onAction?.call(actionId, {
            'score': newScore,
            'highest': highest,
            'moves': newMoves,
            'won': false,
          });
        }
      }
    }

    void newGame() {
      ephemeral.set('$path#smg_round', round + 1);
      // Clearing to null makes the read above fall back to the freshly-seeded
      // starter board on the next build.
      ephemeral.set(boardKey, null);
      ephemeral.set('$path#smg_score', 0);
      ephemeral.set('$path#smg_moves', 0);
      ephemeral.set('$path#smg_over', false);
      ephemeral.set('$path#smg_won', false);
      // Best intentionally survives New Game — that's what "best" means.
    }

    Widget tile(int v) {
      final strength = _smgTileStrength(v, winValue);
      final bg = v == 0
          ? tok.surfaceInset
          : Color.alphaBlend(
              tok.accent.withOpacity(0.10 + 0.85 * strength),
              tok.surfaceAlt,
            );
      // Past mid-ramp the accent dominates the blend, so flip to onAccent for
      // contrast instead of guessing per value.
      final fg = strength > 0.45 ? tok.onAccent : tok.text;
      return AnimatedContainer(
        duration: noAnim ? Duration.zero : const Duration(milliseconds: 140),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: tok.brFor('control'),
        ),
        alignment: Alignment.center,
        child: v == 0
            ? const SizedBox.shrink()
            : AnimatedSwitcher(
                duration: noAnim
                    ? Duration.zero
                    : const Duration(milliseconds: 140),
                transitionBuilder: (child, anim) =>
                    ScaleTransition(scale: anim, child: child),
                child: Padding(
                  key: ValueKey(v),
                  padding: const EdgeInsets.all(4),
                  child: FittedBox(
                    child: Text('$v', style: tok.headingStyle('h3', color: fg)),
                  ),
                ),
              ),
      );
    }

    Widget grid = AspectRatio(
      aspectRatio: 1,
      child: Container(
        padding: EdgeInsets.all(tok.space('xtight')),
        decoration: BoxDecoration(
          color: tok.surfaceAlt,
          borderRadius: tok.brFor('card'),
          border: Border.all(color: tok.hairline),
        ),
        child: Column(
          children: [
            for (var r = 0; r < n; r++)
              Expanded(
                child: Row(
                  children: [
                    for (var c = 0; c < n; c++)
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.all(tok.space('xtight') / 2),
                          child: tile(board[r * n + c]),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );

    if (over) {
      grid = Stack(
        children: [
          grid,
          Positioned.fill(
            child: Container(
              decoration: BoxDecoration(
                color: tok.bg.withOpacity(0.72),
                borderRadius: tok.brFor('card'),
              ),
              alignment: Alignment.center,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Game over', style: tok.headingStyle('h3')),
                  SizedBox(height: tok.space('xtight')),
                  Text(
                    'Score $score',
                    style: tok.bodyStyle('md', color: tok.textMuted),
                  ),
                  _gameGhostButton(
                    tok,
                    icon: Icons.refresh,
                    label: 'New Game',
                    onTap: editing ? null : newGame,
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    // Gestures + keys attach only OUTSIDE Edit Mode: the owner's canvas is a
    // static preview board. The board is captured into `boardInner` BEFORE the
    // reassignment — the Builder closure runs later, and reading `grid` there
    // would see the Focus wrapper itself (a self-referential widget loop).
    if (!editing) {
      final boardInner = grid;
      grid = Focus(
        // Arrow keys work only while the board itself holds focus (tap it
        // first) — a page with a text input and a game must never have the
        // game eat arrows globally.
        onKeyEvent: (fNode, event) {
          if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
            return KeyEventResult.ignored;
          }
          final k = event.logicalKey;
          if (k == LogicalKeyboardKey.arrowLeft) {
            move(0);
            return KeyEventResult.handled;
          }
          if (k == LogicalKeyboardKey.arrowRight) {
            move(1);
            return KeyEventResult.handled;
          }
          if (k == LogicalKeyboardKey.arrowUp) {
            move(2);
            return KeyEventResult.handled;
          }
          if (k == LogicalKeyboardKey.arrowDown) {
            move(3);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Builder(
          builder: (fCtx) {
            // Cumulative drag distance, shared by the pan closures. A build-
            // scope variable is safe: nothing notifies (so nothing rebuilds)
            // between pan-start and pan-end. Velocity-only detection shipped
            // first and made the board feel DEAD on web — a deliberate mouse
            // drag is slow, so fling velocity never crossed the threshold.
            // Distance is intent; velocity is only the quick-flick fallback.
            var drag = Offset.zero;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Focus.of(fCtx).requestFocus(),
              onPanStart: (_) {
                drag = Offset.zero;
                // A swipe is an obvious "I'm playing" signal — grab focus so
                // arrow keys work immediately afterwards without a tap.
                Focus.of(fCtx).requestFocus();
              },
              onPanUpdate: (d) => drag += d.delta,
              onPanEnd: (d) {
                var dx = drag.dx;
                var dy = drag.dy;
                // 24px of travel is a swipe at ANY speed; fall back to fling
                // velocity for flicks whose travel landed before recognition.
                if (drag.distance < 24) {
                  final v = d.velocity.pixelsPerSecond;
                  if (v.distance < 120) return;
                  dx = v.dx;
                  dy = v.dy;
                }
                if (dx.abs() >= dy.abs()) {
                  move(dx > 0 ? 1 : 0);
                } else {
                  move(dy > 0 ? 3 : 2);
                }
              },
              child: boardInner,
            );
          },
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title.isNotEmpty) ...[
          Text(title, style: tok.headingStyle('h3')),
          SizedBox(height: tok.space('tight')),
        ],
        // RENDER-PLAN: the stats on the left, the button on the right, and the
        // button under the stats when both do not fit (it ran off the edge at
        // Android's 2.0x text).
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: tok.space('tight'),
          children: [
            // A Wrap, not a Row: at the largest text two chips can be
            // wider than the page, and they stack rather than overflow.
            Wrap(
              spacing: tok.space('tight'),
              runSpacing: tok.space('tight'),
              children: [
                _gameStatChip(tok, 'Score', '$score'),
                _gameStatChip(tok, 'Best', '$best'),
              ],
            ),
            _gameGhostButton(
              tok,
              icon: Icons.refresh,
              label: 'New Game',
              onTap: editing ? null : newGame,
            ),
          ],
        ),
        SizedBox(height: tok.space('snug')),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: grid,
          ),
        ),
        // Always-visible D-pad: the guaranteed input on every platform.
        // Swipe and arrow keys are the fast paths, but both have failure
        // modes (gesture-arena quirks, focus not held) that read as "the
        // game is broken" — a visible control can't fail silently.
        SizedBox(height: tok.space('tight')),
        Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final e in const [
                [Icons.keyboard_arrow_left, 0],
                [Icons.keyboard_arrow_up, 2],
                [Icons.keyboard_arrow_down, 3],
                [Icons.keyboard_arrow_right, 1],
              ])
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: tok.space('xtight') / 2,
                  ),
                  child: InkWell(
                    onTap: (editing || over)
                        ? null
                        : () => move(e[1] as int),
                    borderRadius: tok.brFor('control'),
                    child: Container(
                      width: 48,
                      height: 40,
                      decoration: BoxDecoration(
                        color: tok.surfaceAlt,
                        border: Border.all(color: tok.hairline),
                        borderRadius: tok.brFor('control'),
                      ),
                      child: Icon(
                        e[0] as IconData,
                        size: 22,
                        color: over ? tok.textFaint : tok.text,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (won && !over) ...[
          SizedBox(height: tok.space('tight')),
          Text(
            'You made $winValue – keep going!',
            style: tok.bodyStyle(
              'sm',
              weight: 'semibold',
              color: tok.toneInk('success'),
            ),
          ),
        ],
      ],
    );
  }

  // Starter board for (path, round): two tiles, 2s with a 10% chance of a 4.
  // Seeded so build stays pure — see the section header.
  List<int> _smgInitBoard(int n, int seed) {
    final rnd = math.Random(seed);
    final board = List<int>.filled(n * n, 0);
    var placed = 0;
    while (placed < 2) {
      final i = rnd.nextInt(n * n);
      if (board[i] == 0) {
        board[i] = rnd.nextInt(10) == 0 ? 4 : 2;
        placed++;
      }
    }
    return board;
  }

  // Slide-and-merge one line toward index 0. Each tile merges at most once per
  // move — consuming equal pairs strictly left-to-right over the compacted
  // line IS that rule (2 2 2 → 4 2, never 8; 4 4 8 → 8 8, not 16).
  List<int> _smgSlideLine(List<int> line, List<int> gained) {
    final vals = line.where((v) => v != 0).toList();
    final out = <int>[];
    var i = 0;
    while (i < vals.length) {
      if (i + 1 < vals.length && vals[i] == vals[i + 1]) {
        out.add(vals[i] * 2);
        gained.add(vals[i] * 2);
        i += 2;
      } else {
        out.add(vals[i]);
        i += 1;
      }
    }
    while (out.length < line.length) {
      out.add(0);
    }
    return out;
  }

  // Dead board = no empty cell (checked by the caller) and no adjacent equal
  // pair in either direction.
  bool _smgDead(List<int> b, int n) {
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < n; c++) {
        final v = b[r * n + c];
        if (c + 1 < n && b[r * n + c + 1] == v) return false;
        if (r + 1 < n && b[(r + 1) * n + c] == v) return false;
      }
    }
    return true;
  }

  // Color-ramp position for a tile: log2 depth normalized against the win
  // tile, so a 3×3/win-64 board sweeps the full accent ramp just like 2048.
  double _smgTileStrength(int v, int winValue) {
    if (v <= 0) return 0;
    final depth = math.log(v) / math.ln2;
    final span = math.max(math.log(winValue) / math.ln2, 2.0);
    return ((depth - 1) / (span - 1)).clamp(0.0, 1.0).toDouble();
  }

  // WORDGUESS — Wordle-family guessing over a REQUIRED `word` (usually a
  // binding like "$state.daily_word"). Any alphabetic guess of the right
  // length is accepted — there is deliberately NO dictionary here, and we
  // don't pretend otherwise. Ephemeral slots are keyed by the RESOLVED word's
  // hash (the Quiz selKey trick), so a new daily word resets every board with
  // zero wiring. Contract: action_id fires once at the end with
  // {won, guesses_used, word}; bind mirrors `won`.
  Widget _wordGuess(BuildContext context) {
    final tok = t(context);
    final editing = EditScope.of(context);
    final noAnim = editing || MediaQuery.of(context).disableAnimations;
    final word = StateResolver.resolveString(node['word'], state)
        .toUpperCase()
        .replaceAll(RegExp(r'[^A-Z]'), '');
    if (word.isEmpty) {
      // Unresolved/missing word (e.g. the daily word isn't published yet):
      // degrade to the house empty state, never a crash.
      return _inlineEmpty(context, node['empty']) ??
          _emptyStateView(
            context,
            '🔤',
            'Word guess',
            'No word set yet – check back soon.',
          );
    }
    final maxGuesses = (_optInt(node['max_guesses']) ?? 6).clamp(1, 12);
    final kbRaw = node['keyboard'];
    final showKeyboard = kbRaw == null
        ? true
        : StateResolver.resolveBool(kbRaw, state);
    final actionId = node['action_id'] as String?;
    final bind = node['bind'] as String?;
    final normalizedBind = bind != null
        ? StateResolver.normalizeBind(bind)
        : null;

    final baseKey = '$path#wg_${word.hashCode}';
    final guesses = ephemeral.get<List<String>>('$baseKey/g', const <String>[]);
    final cur = ephemeral.get<String>('$baseKey/cur', '');
    final wonGame = guesses.isNotEmpty && guesses.last == word;
    final done = wonGame || guesses.length >= maxGuesses;

    void finish(List<String> gs, bool didWin) {
      // Guarded by its own slot: rebuilds re-enter this builder constantly,
      // but the outcome must cross the boundary ONCE.
      if (ephemeral.get<bool>('$baseKey/fired', false)) return;
      ephemeral.set('$baseKey/fired', true);
      if (normalizedBind != null) {
        onAction?.call('__input_update__', {
          'bind': normalizedBind,
          'value': didWin,
        });
      }
      if (actionId != null) {
        onAction?.call(actionId, {
          'won': didWin,
          'guesses_used': gs.length,
          'word': word,
        });
      }
    }

    void typeLetter(String ch) {
      if (done || cur.length >= word.length) return;
      ephemeral.set('$baseKey/cur', cur + ch);
    }

    void backspace() {
      if (done || cur.isEmpty) return;
      ephemeral.set('$baseKey/cur', cur.substring(0, cur.length - 1));
    }

    void submit() {
      if (done || cur.length != word.length) return;
      final gs = [...guesses, cur];
      ephemeral.set('$baseKey/g', gs);
      ephemeral.set('$baseKey/cur', '');
      if (cur == word) {
        finish(gs, true);
      } else if (gs.length >= maxGuesses) {
        finish(gs, false);
      }
    }

    // Best-known status per letter for the keyboard (2 exact > 1 present >
    // 0 absent; unknown keys stay neutral).
    final keyStatus = <String, int>{};
    for (final g in guesses) {
      final sc = _wgScore(g, word);
      for (var i = 0; i < g.length && i < sc.length; i++) {
        if (sc[i] > (keyStatus[g[i]] ?? -1)) keyStatus[g[i]] = sc[i];
      }
    }

    Widget tileFor(String? ch, int status, {required bool submitted}) {
      Color bg = tok.surface;
      Color border = tok.border;
      Color fg = tok.text;
      if (submitted) {
        if (status == 2) {
          bg = tok.toneColor('success');
          fg = tok.onAccent;
          border = bg;
        } else if (status == 1) {
          bg = tok.toneColor('warning');
          fg = tok.onAccent;
          border = bg;
        } else {
          bg = tok.surfaceAlt;
          fg = tok.textMuted;
          border = tok.surfaceAlt;
        }
      } else if (ch != null) {
        border = tok.textMuted;
      }
      return AspectRatio(
        aspectRatio: 1,
        child: AnimatedContainer(
          duration: noAnim ? Duration.zero : const Duration(milliseconds: 180),
          margin: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            color: bg,
            border: Border.all(color: border),
            borderRadius: tok.brFor('control'),
          ),
          alignment: Alignment.center,
          child: AnimatedSwitcher(
            duration: noAnim
                ? Duration.zero
                : const Duration(milliseconds: 180),
            transitionBuilder: (child, anim) =>
                ScaleTransition(scale: anim, child: child),
            child: Text(
              ch ?? '',
              key: ValueKey('${ch ?? ''}·$status'),
              style: tok.bodyStyle('lg', weight: 'bold', color: fg),
            ),
          ),
        ),
      );
    }

    final rows = <Widget>[];
    for (var r = 0; r < maxGuesses; r++) {
      final cells = <Widget>[];
      if (r < guesses.length) {
        final g = guesses[r];
        final sc = _wgScore(g, word);
        for (var i = 0; i < word.length; i++) {
          cells.add(
            Expanded(
              child: tileFor(
                i < g.length ? g[i] : null,
                i < sc.length ? sc[i] : 0,
                submitted: true,
              ),
            ),
          );
        }
      } else if (r == guesses.length && !done) {
        for (var i = 0; i < word.length; i++) {
          cells.add(
            Expanded(
              child: tileFor(
                i < cur.length ? cur[i] : null,
                -1,
                submitted: false,
              ),
            ),
          );
        }
      } else {
        for (var i = 0; i < word.length; i++) {
          cells.add(Expanded(child: tileFor(null, -1, submitted: false)));
        }
      }
      rows.add(Row(children: cells));
    }

    Widget board = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: math.min(360.0, 56.0 * word.length),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: rows),
    );

    if (!editing && !done) {
      // Captured before the reassignment — see SlideMergeGrid's boardInner.
      final boardInner = board;
      board = Focus(
        // Physical keys only while the board holds focus (tap it first) —
        // same rule as SlideMergeGrid: never steal keys globally.
        onKeyEvent: (fNode, event) {
          if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
            return KeyEventResult.ignored;
          }
          if (event.logicalKey == LogicalKeyboardKey.enter) {
            submit();
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.backspace) {
            backspace();
            return KeyEventResult.handled;
          }
          final ch = event.character?.toUpperCase();
          if (ch != null &&
              ch.length == 1 &&
              ch.codeUnitAt(0) >= 65 &&
              ch.codeUnitAt(0) <= 90) {
            typeLetter(ch);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Builder(
          builder: (fCtx) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Focus.of(fCtx).requestFocus(),
            child: boardInner,
          ),
        ),
      );
    }

    Widget kbKey(
      String label, {
      VoidCallback? onTap,
      int flex = 2,
      int status = -1,
    }) {
      Color bg = tok.surfaceAlt;
      Color fg = tok.text;
      if (status == 2) {
        bg = tok.toneColor('success');
        fg = tok.onAccent;
      } else if (status == 1) {
        bg = tok.toneColor('warning');
        fg = tok.onAccent;
      } else if (status == 0) {
        bg = tok.surfaceInset;
        fg = tok.textFaint;
      }
      return Expanded(
        flex: flex,
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: InkWell(
            onTap: (editing || done) ? null : onTap,
            borderRadius: tok.brFor('control'),
            child: Container(
              height: 42,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: tok.brFor('control'),
              ),
              child: Text(
                label,
                style: tok.bodyStyle('sm', weight: 'semibold', color: fg),
              ),
            ),
          ),
        ),
      );
    }

    Widget keyboardRow(String letters, {bool specials = false}) {
      return Row(
        children: [
          if (specials)
            kbKey('⏎', flex: 3, onTap: submit),
          for (final ch in letters.split(''))
            kbKey(ch, status: keyStatus[ch] ?? -1, onTap: () => typeLetter(ch)),
          if (specials)
            kbKey('⌫', flex: 3, onTap: backspace),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Center(child: board),
        if (done) ...[
          SizedBox(height: tok.space('snug')),
          Container(
            width: double.infinity,
            padding: tok.pad('snug'),
            decoration: BoxDecoration(
              color: wonGame ? tok.toneSoft('success') : tok.toneSoft('danger'),
              borderRadius: tok.brFor('control'),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  wonGame
                      ? 'Solved in ${guesses.length}/$maxGuesses'
                      : 'Out of guesses – it was $word',
                  style: tok.bodyStyle(
                    'md',
                    weight: 'semibold',
                    color: tok.toneInk(wonGame ? 'success' : 'danger'),
                  ),
                ),
                _gameGhostButton(
                  tok,
                  icon: Icons.refresh,
                  label: 'Play again',
                  // Clearing the wg_ prefix drops every word-hash slot at
                  // once (guesses, current entry, fired-guard).
                  onTap: () => ephemeral.clearPrefix('$path#wg_'),
                ),
              ],
            ),
          ),
        ],
        if (showKeyboard && !done) ...[
          SizedBox(height: tok.space('snug')),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  keyboardRow('QWERTYUIOP'),
                  keyboardRow('ASDFGHJKL'),
                  keyboardRow('ZXCVBNM', specials: true),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  // Wordle's count-aware two-pass scoring: exact matches consume their letter
  // FIRST, then "present" marks spend what's left — so guessing EE against
  // ROBE yellows only one E. 0=absent 1=present 2=exact.
  List<int> _wgScore(String guess, String word) {
    final res = List<int>.filled(guess.length, 0);
    final remaining = <String, int>{};
    for (var i = 0; i < word.length; i++) {
      if (i < guess.length && guess[i] == word[i]) {
        res[i] = 2;
      } else {
        remaining[word[i]] = (remaining[word[i]] ?? 0) + 1;
      }
    }
    for (var i = 0; i < guess.length; i++) {
      if (res[i] == 2) continue;
      final c = guess[i];
      if ((remaining[c] ?? 0) > 0) {
        res[i] = 1;
        remaining[c] = remaining[c]! - 1;
      }
    }
    return res;
  }

  // MEMORYGRID — pair matching. Faces come from `data_source` (or a built-in
  // emoji set sized by `pairs`); slots carry the deck's content hash so an
  // edited pair list deals a fresh board instead of pointing stale indices at
  // different cards. Contract: action_id fires once on completion with
  // {moves, pairs, seconds}; bind mirrors the move count.
  Widget _memoryGrid(BuildContext context) {
    final tok = t(context);
    final editing = EditScope.of(context);
    final noAnim = editing || MediaQuery.of(context).disableAnimations;
    final columns = (_optInt(node['columns']) ?? 4).clamp(2, 8);
    final actionId = node['action_id'] as String?;
    final bind = node['bind'] as String?;
    final normalizedBind = bind != null
        ? StateResolver.normalizeBind(bind)
        : null;

    // Normalize pair items: maps need an id + a face; a bare string is both.
    final raw = StateResolver.resolveList(node['data_source'], state);
    final items = <Map<String, String>>[];
    for (final o in raw) {
      if (o is Map) {
        final face = StateResolver.resolveString(
          o['emoji'] ?? o['image'] ?? o['label'],
          state,
        );
        if (face.isEmpty) continue; // junk row — skip, never throw
        final id = StateResolver.resolveString(o['id'], state);
        items.add({
          'id': id.isNotEmpty ? id : face,
          'face': face,
          'kind': o['image'] != null
              ? 'image'
              : (o['emoji'] != null ? 'emoji' : 'label'),
        });
      } else {
        final s = StateResolver.resolveString(o, state);
        if (s.isEmpty) continue;
        items.add({'id': s, 'face': s, 'kind': 'label'});
      }
    }
    if (items.isEmpty) {
      final pairs = (_optInt(node['pairs']) ?? 8).clamp(2, 12);
      for (final e in _RenderNode._memDefaultFaces.take(pairs)) {
        items.add({'id': e, 'face': e, 'kind': 'emoji'});
      }
    }
    // De-dupe ids (two rows sharing an id would make an unwinnable
    // 4-of-a-kind), then cap at 12 pairs for layout sanity.
    final seenIds = <String>{};
    final deckItems = [
      for (final it in items)
        if (seenIds.add(it['id']!)) it,
    ].take(12).toList();
    final pairCount = deckItems.length;
    if (pairCount < 2) {
      return _inlineEmpty(context, node['empty']) ??
          _emptyStateView(context, '🃏', 'Memory', 'Add at least two pairs.');
    }

    final contentHash = deckItems.map((e) => e['id']).join('|').hashCode;
    final round = ephemeral.get<int>('$path#mem_round', 0);
    // Deal order is derived, not stored — seeded by (path, content, round).
    final order = _shuffledIndices(
      pairCount * 2,
      path.hashCode ^ contentHash ^ round,
    );
    final doneKey = '$path#mem_done_$contentHash';
    final upKey = '$path#mem_up_$contentHash';
    final movesKey = '$path#mem_moves_$contentHash';
    final t0Key = '$path#mem_t0_$contentHash';
    final firedKey = '$path#mem_fired_$contentHash';
    final doneIds = ephemeral.get<List<String>>(doneKey, const <String>[]);
    final up = ephemeral.get<List<int>>(upKey, const <int>[]);
    final movesN = ephemeral.get<int>(movesKey, 0);
    final t0 = ephemeral.get<int>(t0Key, 0);
    final complete = doneIds.length >= pairCount;

    void reset() {
      ephemeral.set('$path#mem_round', round + 1);
      ephemeral.set(doneKey, const <String>[]);
      ephemeral.set(upKey, const <int>[]);
      ephemeral.set(movesKey, 0);
      ephemeral.set(t0Key, 0);
      ephemeral.set(firedKey, false);
      // Bump the generation so an in-flight mismatch flip-back dies quietly.
      ephemeral.set(
        '$path#mem_gen',
        ephemeral.get<int>('$path#mem_gen', 0) + 1,
      );
    }

    void tap(int g) {
      if (complete || up.length >= 2 || up.contains(g)) return;
      final item = deckItems[order[g] ~/ 2];
      final id = item['id']!;
      if (doneIds.contains(id)) return;
      if (t0 == 0) {
        // The round clock starts at the FIRST flip (a board sitting open all
        // day is not a slow game). A stored timestamp, never a ticking timer.
        ephemeral.set(t0Key, DateTime.now().millisecondsSinceEpoch);
      }
      final newUp = [...up, g];
      ephemeral.set(upKey, newUp);
      if (newUp.length < 2) return;
      final newMoves = movesN + 1;
      ephemeral.set(movesKey, newMoves);
      if (normalizedBind != null) {
        onAction?.call('__input_update__', {
          'bind': normalizedBind,
          'value': newMoves,
        });
      }
      final a = deckItems[order[newUp[0]] ~/ 2]['id'];
      final b = deckItems[order[newUp[1]] ~/ 2]['id'];
      if (a == b) {
        final newDone = [...doneIds, id];
        ephemeral.set(doneKey, newDone);
        ephemeral.set(upKey, const <int>[]);
        if (newDone.length >= pairCount &&
            !ephemeral.get<bool>(firedKey, false)) {
          ephemeral.set(firedKey, true);
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          final startMs = t0 != 0 ? t0 : nowMs;
          if (actionId != null) {
            onAction?.call(actionId, {
              'moves': newMoves,
              'pairs': pairCount,
              'seconds': ((nowMs - startMs) / 1000).round(),
            });
          }
        }
      } else {
        // Flip back after a beat. The generation guard means a Play Again (or
        // a deck edit) during the 700ms can't resurrect the dead pair.
        final gen = ephemeral.get<int>('$path#mem_gen', 0) + 1;
        ephemeral.set('$path#mem_gen', gen);
        Future.delayed(const Duration(milliseconds: 700), () {
          if (ephemeral.get<int>('$path#mem_gen', 0) != gen) return;
          ephemeral.set(upKey, const <int>[]);
        });
      }
    }

    Widget card(int g) {
      final item = deckItems[order[g] ~/ 2];
      final matched = doneIds.contains(item['id']);
      final faceUp = matched || up.contains(g);
      Widget face;
      if (!faceUp) {
        face = Center(
          child: Icon(Icons.help_outline, color: tok.accent.withOpacity(0.5)),
        );
      } else if (item['kind'] == 'image') {
        face = ClipRRect(
          borderRadius: tok.brFor('control'),
          child: Image.network(
            item['face']!,
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            errorBuilder: (_, __, ___) => Center(
              child: Icon(Icons.image_not_supported, color: tok.textMuted),
            ),
          ),
        );
      } else if (item['kind'] == 'emoji') {
        face = Center(
          child: Text(item['face']!, style: const TextStyle(fontSize: 30)),
        );
      } else {
        face = Center(
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Text(
              item['face']!,
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: tok.bodyStyle('sm', weight: 'semibold'),
            ),
          ),
        );
      }
      return AspectRatio(
        aspectRatio: 1,
        child: InkWell(
          onTap: (editing || faceUp || complete) ? null : () => tap(g),
          borderRadius: tok.brFor('control'),
          child: AnimatedContainer(
            duration: noAnim
                ? Duration.zero
                : const Duration(milliseconds: 200),
            decoration: BoxDecoration(
              color: matched
                  ? tok.accentSoft
                  : (faceUp ? tok.surface : tok.surfaceAlt),
              border: Border.all(color: faceUp ? tok.border : tok.hairline),
              borderRadius: tok.brFor('control'),
            ),
            child: AnimatedSwitcher(
              duration: noAnim
                  ? Duration.zero
                  : const Duration(milliseconds: 200),
              // Pop-flip: a scale switch reads as a card turn without a 3D
              // transform matrix.
              transitionBuilder: (child, anim) =>
                  ScaleTransition(scale: anim, child: child),
              child: KeyedSubtree(key: ValueKey(faceUp), child: face),
            ),
          ),
        ),
      );
    }

    final totalCards = pairCount * 2;
    final rowCount = (totalCards / columns).ceil();
    final gridRows = <Widget>[
      for (var r = 0; r < rowCount; r++)
        Row(
          children: [
            for (var c = 0; c < columns; c++)
              Expanded(
                child: Padding(
                  padding: EdgeInsets.all(tok.space('xtight') / 2),
                  child: r * columns + c < totalCards
                      ? card(r * columns + c)
                      : const SizedBox.shrink(),
                ),
              ),
          ],
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // RENDER-PLAN: the stats on the left, the button on the right, and the
        // button under the stats when both do not fit (it ran off the edge at
        // Android's 2.0x text).
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: tok.space('tight'),
          children: [
            // A Wrap, not a Row: at the largest text two chips can be
            // wider than the page, and they stack rather than overflow.
            Wrap(
              spacing: tok.space('tight'),
              runSpacing: tok.space('tight'),
              children: [
                _gameStatChip(tok, 'Moves', '$movesN'),
                _gameStatChip(tok, 'Found', '${doneIds.length}/$pairCount'),
              ],
            ),
            _gameGhostButton(
              tok,
              icon: Icons.refresh,
              label: 'Play again',
              onTap: editing ? null : reset,
            ),
          ],
        ),
        SizedBox(height: tok.space('snug')),
        ...gridRows,
        if (complete) ...[
          SizedBox(height: tok.space('snug')),
          Container(
            width: double.infinity,
            padding: tok.pad('snug'),
            decoration: BoxDecoration(
              color: tok.accentSoft,
              borderRadius: tok.brFor('control'),
            ),
            child: Text(
              'All $pairCount pairs found in $movesN moves!',
              style: tok.bodyStyle(
                'md',
                weight: 'semibold',
                color: tok.accentStrong,
              ),
            ),
          ),
        ],
      ],
    );
  }

  // DICEROLLER — N dice, M sides. The roll "shuffle" is pure theatre (staged
  // Future.delayed frames guarded by a generation counter, so a re-roll or a
  // reset can't leave a stale frame behind); only the SETTLED result leaves
  // the renderer: action_id {values, total} + bind(total), once per roll.
  Widget _diceRoller(BuildContext context) {
    final tok = t(context);
    final editing = EditScope.of(context);
    final noAnim = editing || MediaQuery.of(context).disableAnimations;
    final diceN = (_optInt(node['dice']) ?? 2).clamp(1, 8);
    final sides = (_optInt(node['sides']) ?? 6).clamp(2, 100);
    final ahRaw = node['allow_hold'];
    // Guarded like ReactionBar's reactions_enabled: resolveBool is never
    // handed a null.
    final allowHold = ahRaw != null && StateResolver.resolveBool(ahRaw, state);
    final labelRaw = StateResolver.resolveString(node['label'], state);
    final rollLabel = labelRaw.isEmpty ? 'Roll' : labelRaw;
    final tone = node['tone'] as String?;
    final accent = (tone != null && tone.isNotEmpty)
        ? tok.toneColor(tone)
        : tok.accent;
    final actionId = node['action_id'] as String?;
    final bind = node['bind'] as String?;
    final normalizedBind = bind != null
        ? StateResolver.normalizeBind(bind)
        : null;

    var vals = ephemeral.get<List<int>>('$path#dice_vals', const <int>[]);
    if (vals.length != diceN) {
      // A live `dice` prop edit mid-session: rebuild a neutral face row
      // rather than indexing a stale list.
      vals = List<int>.filled(diceN, 1);
    }
    final held = ephemeral.get<List<int>>('$path#dice_held', const <int>[]);
    final rolling = ephemeral.get<bool>('$path#dice_rolling', false);
    final shownVals = vals;

    void settle(List<int> result) {
      ephemeral.set('$path#dice_vals', result);
      ephemeral.set('$path#dice_rolling', false);
      // Holds are a between-roll gesture: without allow_hold they'd be
      // unreachable UI state, so clear defensively.
      if (!allowHold) ephemeral.set('$path#dice_held', const <int>[]);
      final total = result.fold<int>(0, (a, v) => a + v);
      if (normalizedBind != null) {
        onAction?.call('__input_update__', {
          'bind': normalizedBind,
          'value': total,
        });
      }
      if (actionId != null) {
        onAction?.call(actionId, {'values': result, 'total': total});
      }
    }

    void roll() {
      if (rolling) return;
      final rnd = math.Random();
      List<int> cast() => [
            for (var i = 0; i < diceN; i++)
              (allowHold && held.contains(i))
                  ? shownVals[i]
                  : rnd.nextInt(sides) + 1,
          ];
      final result = cast();
      final gen = ephemeral.get<int>('$path#dice_gen', 0) + 1;
      ephemeral.set('$path#dice_gen', gen);
      if (noAnim) {
        // Reduce-motion settles instantly — the shuffle is decorative.
        settle(result);
        return;
      }
      ephemeral.set('$path#dice_rolling', true);
      for (var step = 1; step <= 3; step++) {
        Future.delayed(Duration(milliseconds: 90 * step), () {
          if (ephemeral.get<int>('$path#dice_gen', 0) != gen) return;
          // Shuffle frame only — never the result, so the settle below can't
          // disagree with what was reported.
          ephemeral.set('$path#dice_vals', cast());
        });
      }
      Future.delayed(const Duration(milliseconds: 380), () {
        if (ephemeral.get<int>('$path#dice_gen', 0) != gen) return;
        settle(result);
      });
    }

    Widget die(int i) {
      final v = shownVals[i];
      final isHeld = allowHold && held.contains(i);
      final face = sides == 6
          ? _dicePips(v, tok.text)
          : Center(
              child: FittedBox(
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Text('$v', style: tok.statValueStyle()),
                ),
              ),
            );
      return InkWell(
        onTap: (allowHold && !rolling && !editing)
            ? () {
                ephemeral.set(
                  '$path#dice_held',
                  isHeld
                      ? held.where((k) => k != i).toList()
                      : [...held, i],
                );
              }
            : null,
        borderRadius: tok.brFor('control'),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: noAnim
                  ? Duration.zero
                  : const Duration(milliseconds: 120),
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: tok.surface,
                borderRadius: tok.brFor('control'),
                border: Border.all(
                  color: isHeld ? accent : tok.border,
                  width: isHeld ? 2 : 1,
                ),
              ),
              child: face,
            ),
            if (allowHold)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  // A space when not held keeps the row height stable, so
                  // toggling a hold doesn't shift the whole strip.
                  isHeld ? 'HELD' : ' ',
                  style: tok.headingStyle(
                    'overline',
                    color: isHeld ? accent : tok.textFaint,
                  ),
                ),
              ),
          ],
        ),
      );
    }

    final total = shownVals.fold<int>(0, (a, v) => a + v);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: tok.space('tight'),
          runSpacing: tok.space('tight'),
          children: [for (var i = 0; i < diceN; i++) die(i)],
        ),
        SizedBox(height: tok.space('snug')),
        // The Roll button and the total side by side, the total under the
        // button when both do not fit (the largest text, a wide face).
        Wrap(
          spacing: tok.space('snug'),
          runSpacing: tok.space('tight'),
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: (rolling || editing) ? null : roll,
              icon: const Icon(Icons.casino),
              label: Text(rolling ? '…' : rollLabel),
              style: FilledButton.styleFrom(backgroundColor: accent),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Total',
                  style: tok.headingStyle('overline', color: tok.textMuted),
                ),
                SizedBox(width: tok.space('xtight')),
                Text('$total', style: tok.statValueStyle(color: accent)),
              ],
            ),
          ],
        ),
        if (allowHold) ...[
          SizedBox(height: tok.space('xtight')),
          Text(
            'Tap a die to hold it between rolls.',
            style: tok.bodyStyle('sm', color: tok.textMuted),
          ),
        ],
      ],
    );
  }

  // d6 pips by layout (a 3×3 dot grid), not a painter — plain rows scale with
  // the die box for free and match how this file prefers layout over canvas.
  Widget _dicePips(int v, Color color) {
    const layouts = {
      1: [4],
      2: [0, 8],
      3: [0, 4, 8],
      4: [0, 2, 6, 8],
      5: [0, 2, 4, 6, 8],
      6: [0, 2, 3, 5, 6, 8],
    };
    final on = layouts[v] ?? const [4];
    return Padding(
      padding: const EdgeInsets.all(10),
      child: Column(
        children: [
          for (var r = 0; r < 3; r++)
            Expanded(
              child: Row(
                children: [
                  for (var c = 0; c < 3; c++)
                    Expanded(
                      child: Center(
                        child: on.contains(r * 3 + c)
                            ? Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: color,
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // CARDDECK — tap the pile, draw `count`. The deck ORDER is derived from a
  // (path, content, round) seed like MemoryGrid's shuffle; only the draw
  // pointer and the last-drawn hand are stored. Contract: action_id fires per
  // draw with {cards, remaining}; bind mirrors the last drawn card map.
  Widget _cardDeck(BuildContext context) {
    final tok = t(context);
    final editing = EditScope.of(context);
    final noAnim = editing || MediaQuery.of(context).disableAnimations;
    final actionId = node['action_id'] as String?;
    final bind = node['bind'] as String?;
    final normalizedBind = bind != null
        ? StateResolver.normalizeBind(bind)
        : null;
    final title = StateResolver.resolveString(node['title'], state);
    final count = (_optInt(node['count']) ?? 1).clamp(1, 10);
    final reshuffleRaw = node['reshuffle'];
    final reshuffle = reshuffleRaw == null
        ? true
        : StateResolver.resolveBool(reshuffleRaw, state);

    // Custom deck rows normalized to {id, label, emoji?, image?, detail?};
    // a bare string is its own id and label. Junk rows are skipped.
    final raw = StateResolver.resolveList(node['data_source'], state);
    final deck = <Map<String, dynamic>>[];
    for (final o in raw) {
      if (o is Map) {
        final label = StateResolver.resolveString(
          o['label'] ?? o['name'] ?? o['title'] ?? o['id'],
          state,
        );
        if (label.isEmpty) continue;
        final id = StateResolver.resolveString(o['id'], state);
        final emoji = StateResolver.resolveString(o['emoji'], state);
        final image = StateResolver.resolveString(o['image'], state);
        final detail = StateResolver.resolveString(o['detail'], state);
        deck.add({
          'id': id.isNotEmpty ? id : label,
          'label': label,
          if (emoji.isNotEmpty) 'emoji': emoji,
          if (image.isNotEmpty) 'image': image,
          if (detail.isNotEmpty) 'detail': detail,
        });
      } else {
        final s = StateResolver.resolveString(o, state);
        if (s.isEmpty) continue;
        deck.add({'id': s, 'label': s});
      }
    }
    final standard = deck.isEmpty;
    if (standard) deck.addAll(_deckStandard52());

    final contentHash = deck.map((c) => c['id']).join('|').hashCode;
    final round = ephemeral.get<int>('$path#deck_round', 0);
    final order = _shuffledIndices(
      deck.length,
      path.hashCode ^ contentHash ^ round,
    );
    // Content hash in the keys: an edited deck restarts cleanly instead of
    // pointing a stale pointer/hand at different cards.
    final ptrKey = '$path#deck_ptr_$contentHash';
    final lastKey = '$path#deck_last_$contentHash';
    final ptr = ephemeral.get<int>(ptrKey, 0).clamp(0, deck.length);
    final last = ephemeral.get<List<int>>(lastKey, const <int>[]);
    final remaining = deck.length - ptr;
    final exhausted = remaining <= 0 && !reshuffle;

    void reset() {
      // New round = new seed = new order; pointer and hand restart.
      ephemeral.set('$path#deck_round', round + 1);
      ephemeral.set(ptrKey, 0);
      ephemeral.set(lastKey, const <int>[]);
    }

    void draw() {
      var ord = order;
      var p = ptr;
      if (remaining <= 0) {
        // Exhausted + reshuffle=false is handled by disabling the pile; the
        // reset button owns recovery there.
        if (!reshuffle) return;
        // Auto-reshuffle AND draw in one tap: recompute the next round's
        // order locally with the SAME seed formula the next build will use,
        // so the drawn cards match what the UI shows after the rebuild.
        final nextRound = round + 1;
        ord = _shuffledIndices(
          deck.length,
          path.hashCode ^ contentHash ^ nextRound,
        );
        p = 0;
        ephemeral.set('$path#deck_round', nextRound);
      }
      final take = math.min(count, deck.length - p);
      if (take <= 0) return;
      final drawnIdx = ord.sublist(p, p + take);
      ephemeral.set(ptrKey, p + take);
      ephemeral.set(lastKey, drawnIdx);
      final cards = [for (final i in drawnIdx) deck[i]];
      if (normalizedBind != null) {
        onAction?.call('__input_update__', {
          'bind': normalizedBind,
          'value': cards.last,
        });
      }
      if (actionId != null) {
        onAction?.call(actionId, {
          'cards': cards,
          'remaining': deck.length - (p + take),
        });
      }
    }

    Widget cardFace(Map<String, dynamic> c) {
      final suit = c['suit'] as String?;
      final isRed = suit == 'hearts' || suit == 'diamonds';
      final fg = isRed ? tok.toneColor('danger') : tok.text;
      Widget inner;
      if (standard) {
        inner = Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '${c['rank']}',
              style: tok.bodyStyle('lg', weight: 'bold', color: fg),
            ),
            Text(
              _deckSuitSymbol(suit),
              style: TextStyle(fontSize: 20, color: fg),
            ),
          ],
        );
      } else {
        // CUSTOM decks (dares, prompts, flashcards) carry a sentence, not a
        // rank — the playing-card footprint truncated them to "Speak in an
        // ac…", which reads as a broken draw. Custom faces get a reading-
        // sized card instead: the text IS the game, so it must all show.
        final detail = StateResolver.resolveString(c['detail'], state);
        inner = Padding(
          padding: tok.pad('snug'),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (c['emoji'] != null) ...[
                Text('${c['emoji']}', style: const TextStyle(fontSize: 34)),
                SizedBox(height: tok.space('xtight')),
              ],
              Text(
                '${c['label']}',
                textAlign: TextAlign.center,
                maxLines: 6,
                overflow: TextOverflow.ellipsis,
                style: tok.bodyStyle('md', weight: 'semibold'),
              ),
              if (detail.isNotEmpty) ...[
                SizedBox(height: tok.space('xtight')),
                Text(
                  detail,
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: tok.bodyStyle('sm', color: tok.textMuted),
                ),
              ],
            ],
          ),
        );
        // maxWidth only — a min width could exceed what the Wrap's slot has
        // on a narrow phone (pile + gaps eat ~110px) and overflow instead of
        // shrinking. Natural width up to the reading measure is always safe.
        return Container(
          constraints: const BoxConstraints(maxWidth: 240, minHeight: 110),
          decoration: BoxDecoration(
            color: tok.surface,
            border: Border.all(color: tok.border),
            borderRadius: tok.brFor('card'),
          ),
          child: inner,
        );
      }
      // Standard 52: the compact playing-card footprint fits a rank+suit.
      return Container(
        width: 64,
        height: 92,
        decoration: BoxDecoration(
          color: tok.surface,
          border: Border.all(color: tok.border),
          borderRadius: tok.brFor('control'),
        ),
        child: inner,
      );
    }

    // Face-down pile: three slightly-offset card backs for a stacked look.
    final pile = SizedBox(
      width: 76,
      height: 104,
      child: Stack(
        children: [
          for (var s = 2; s >= 0; s--)
            Positioned(
              left: s * 3.0,
              top: s * 3.0,
              child: Container(
                width: 64,
                height: 92,
                decoration: BoxDecoration(
                  color: s == 0
                      ? (exhausted ? tok.surfaceInset : tok.accentSoft)
                      : tok.surfaceAlt,
                  border: Border.all(color: tok.border),
                  borderRadius: tok.brFor('control'),
                ),
                child: s == 0
                    ? Center(
                        child: Icon(
                          exhausted ? Icons.block : Icons.style,
                          color: exhausted ? tok.textFaint : tok.accentInk,
                        ),
                      )
                    : null,
              ),
            ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title.isNotEmpty) ...[
          Text(title, style: tok.headingStyle('h4')),
          SizedBox(height: tok.space('tight')),
        ],
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Column(
              children: [
                InkWell(
                  onTap: (editing || exhausted) ? null : draw,
                  borderRadius: tok.brFor('control'),
                  child: pile,
                ),
                SizedBox(height: tok.space('xtight')),
                Text(
                  '$remaining left',
                  style: tok.bodyStyle('sm', color: tok.textMuted),
                ),
              ],
            ),
            SizedBox(width: tok.space('snug')),
            Expanded(
              child: last.isEmpty
                  ? Padding(
                      padding: EdgeInsets.only(top: tok.space('relaxed')),
                      child: Text(
                        exhausted
                            ? 'Deck is empty.'
                            : 'Tap the deck to draw${count > 1 ? ' $count' : ''}.',
                        style: tok.bodyStyle('sm', color: tok.textMuted),
                      ),
                    )
                  : AnimatedSwitcher(
                      duration: noAnim
                          ? Duration.zero
                          : const Duration(milliseconds: 220),
                      transitionBuilder: (child, anim) =>
                          ScaleTransition(scale: anim, child: child),
                      // Keyed on the pointer so every draw re-plays the
                      // reveal, even when the same card comes back after a
                      // reshuffle.
                      child: Wrap(
                        key: ValueKey(ptr),
                        spacing: tok.space('tight'),
                        runSpacing: tok.space('tight'),
                        children: [
                          for (final i in last)
                            if (i >= 0 && i < deck.length) cardFace(deck[i]),
                        ],
                      ),
                    ),
            ),
          ],
        ),
        SizedBox(height: tok.space('tight')),
        _gameGhostButton(
          tok,
          icon: Icons.shuffle,
          label: 'Shuffle & reset',
          onTap: editing ? null : reset,
        ),
      ],
    );
  }

  String _deckSuitSymbol(String? suit) {
    switch (suit) {
      case 'spades':
        return '♠';
      case 'hearts':
        return '♥';
      case 'diamonds':
        return '♦';
      case 'clubs':
        return '♣';
    }
    return '';
  }

  // The standard 52-card deck. `value` is 1..13 (A..K) — enough for most
  // house-rule math without dictating aces-high vs aces-low.
  List<Map<String, dynamic>> _deckStandard52() {
    const suits = [
      ['spades', 'S', '♠'],
      ['hearts', 'H', '♥'],
      ['diamonds', 'D', '♦'],
      ['clubs', 'C', '♣'],
    ];
    const ranks = [
      'A', '2', '3', '4', '5', '6', '7', '8', '9', '10', 'J', 'Q', 'K', //
    ];
    return [
      for (final s in suits)
        for (var r = 0; r < ranks.length; r++)
          {
            'id': '${ranks[r]}${s[1]}',
            'label': '${ranks[r]}${s[2]}',
            'rank': ranks[r],
            'suit': s[0],
            'value': r + 1,
          },
    ];
  }
}
