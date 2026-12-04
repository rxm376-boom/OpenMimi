part of '../ast_renderer.dart';

// Reactions, comments, scoreboard, chat, leaderboard, poll, weather, timers, tiles, agenda.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

extension _SocialCardBuilders on _RenderNode {

  // ==========================================================================
  // REACTIONBAR — tappable emoji reactions with counts. TWO modes:
  //  • ONE-PER-PERSON: a fixed emoji `set` + a reactions `data_source`
  //    (collection) + `post_id`. Each viewer picks ONE emoji per post; counts
  //    and the viewer's own highlight are computed here from the synced
  //    reactions (created_by), and the `react` action enforces one-per-person
  //    server-side. Optional `reactions_enabled` lets the owner hide a post's
  //    reactions (non-owners see nothing; the owner sees a dimmed preview).
  //  • LEGACY COUNT: a `reactions` list of {emoji,count}; a tap fires action_id
  //    with the tapped {emoji} merged into action_payload (raw tally, no
  //    per-person identity).
  // ==========================================================================
  Widget _reactionBar(BuildContext context) {
    final tok = t(context);

    final set = StateResolver.resolveList(node['set'], state)
        .map((e) => '$e')
        .where((e) => e.isNotEmpty)
        .toList();

    if (set.isNotEmpty && node['data_source'] != null) {
      // Per-post owner show/hide. The TOGGLE lives in EDIT MODE only; in the
      // normal view a hidden post's reactions simply don't render — for the
      // owner too (they see the published result, not a control).
      final editing = EditScope.of(context);
      final enabledRaw = node['reactions_enabled'];
      final enabled =
          enabledRaw == null ? true : StateResolver.resolveBool(enabledRaw, state);
      // Any host in edit mode (UX-AUDIT-12: co-hosts edit the page too).
      final ownerEditing = editing && _hostViewer(state);
      if (!enabled && !ownerEditing) return const SizedBox.shrink();

      final postId = StateResolver.resolveString(node['post_id'], state);
      final callerId = StateResolver.resolveString(r'$context.caller_id', state);
      final postField = (node['post_field'] ?? 'post_id').toString();
      final emojiField = (node['emoji_field'] ?? 'emoji').toString();

      // This post's reactions → per-emoji counts + the viewer's own pick.
      final rows = StateResolver.resolveList(node['data_source'], state)
          .whereType<Map>()
          .where((m) => '${m[postField] ?? ''}' == postId)
          .toList();
      final counts = <String, int>{};
      String? mine;
      for (final m in rows) {
        final e = '${m[emojiField] ?? ''}';
        if (e.isEmpty) continue;
        counts[e] = (counts[e] ?? 0) + 1;
        if (callerId.isNotEmpty && '${m['created_by'] ?? ''}' == callerId) {
          mine = e;
        }
      }

      final barAction = node['action_id'] as String?;
      final toggleAction = node['toggle_action'] as String?;
      return Opacity(
        opacity: enabled ? 1.0 : 0.5, // dimmed preview when hidden (owner, editing)
        child: Wrap(
          spacing: tok.space('tight'),
          runSpacing: tok.space('tight'),
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final e in set)
              _reactionSetPill(
                tok,
                emoji: e,
                count: counts[e] ?? 0,
                mine: e == mine,
                onTap: barAction == null
                    ? null
                    : () => onAction?.call(
                          barAction,
                          {'post_id': postId, 'emoji': e},
                        ),
              ),
            // Owner show/hide — Edit Mode only.
            if (ownerEditing && toggleAction != null)
              _reactionsToggle(
                tok,
                enabled: enabled,
                onTap: () => onAction?.call(toggleAction, {'post_id': postId}),
              ),
          ],
        ),
      );
    }

    // LEGACY COUNT MODE.
    final reactions = StateResolver.resolveList(
      node['reactions'],
      state,
    ).whereType<Map>().toList();
    final barAction = node['action_id'] as String?;
    final basePayload = StateResolver.resolve(node['action_payload'], state);
    return Wrap(
      spacing: tok.space('tight'),
      runSpacing: tok.space('tight'),
      children: [
        for (final r in reactions)
          _reactionPill(tok, r, barAction, basePayload),
      ],
    );
  }

  // One pill of the one-per-person ReactionBar: emoji + count, highlighted when
  // it's the viewer's own pick (accentSoft fill + accent border, mirroring the
  // selected-answer treatment elsewhere).
  Widget _reactionSetPill(
    DesignTokens tok, {
    required String emoji,
    required int count,
    required bool mine,
    VoidCallback? onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: tok.brFor('pill'),
      child: Container(
        padding: tok.padSymmetric(h: 'snug', v: 'xtight'),
        decoration: BoxDecoration(
          color: mine ? tok.accentSoft : tok.surfaceInset,
          borderRadius: tok.brFor('pill'),
          border: Border.all(color: mine ? tok.accent : tok.hairline),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(emoji, style: const TextStyle(fontSize: 15)),
            if (count > 0) ...[
              SizedBox(width: tok.space('xtight')),
              Text(
                '$count',
                style: tok.bodyStyle(
                  'sm',
                  weight: 'semibold',
                  color: mine ? tok.accentInk : tok.textMuted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // Edit-Mode-only owner control: show/hide this post's reactions. Renders as a
  // small eye / eye-off chip after the pills; a tap fires the app's toggle
  // action (which flips the post's reactions_enabled field).
  Widget _reactionsToggle(
    DesignTokens tok, {
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: tok.brFor('pill'),
      child: Container(
        padding: tok.padSymmetric(h: 'snug', v: 'xtight'),
        decoration: BoxDecoration(
          color: tok.surfaceInset,
          borderRadius: tok.brFor('pill'),
          border: Border.all(color: tok.hairline),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              enabled
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
              size: 14,
              color: tok.textMuted,
            ),
            SizedBox(width: tok.space('xtight')),
            Text(
              enabled ? 'Reactions on' : 'Reactions off',
              style: tok.bodyStyle('sm', color: tok.textMuted),
            ),
          ],
        ),
      ),
    );
  }

  // ==========================================================================
  // COMMENTTHREAD — threaded/nested comments with inline reply + own/owner
  // delete. Batteries-included: it owns its composer inputs, builds the tree by
  // parent_id, and fires action_id to post ({post_id, parent_id, body}) and
  // delete_action to remove (the bare comment id). The data + CRUD live in a
  // comments collection the app declares; this renders and drives them.
  // ==========================================================================
  Widget _commentThread(BuildContext context) {
    final tok = t(context);
    final postId = StateResolver.resolveString(node['post_id'], state);
    final postField = (node['post_field'] ?? 'post_id').toString();
    final parentField = (node['parent_field'] ?? 'parent_id').toString();
    final nameField = (node['name_field'] ?? 'name').toString();
    final bodyField = (node['body_field'] ?? 'body').toString();
    final callerId = StateResolver.resolveString(r'$context.caller_id', state);
    final isOwner = _hostViewer(state);

    final all = StateResolver.resolveList(node['data_source'], state)
        .whereType<Map>()
        .toList();
    final comments = postId.isEmpty
        ? all
        : all.where((c) => '${c[postField] ?? ''}' == postId).toList();

    return _CommentThreadWidget(
      tok: tok,
      comments: comments,
      postId: postId,
      parentField: parentField,
      nameField: nameField,
      bodyField: bodyField,
      callerId: callerId,
      isOwner: isOwner,
      addAction: node['action_id'] as String?,
      deleteAction: node['delete_action'] as String?,
      placeholder: (node['placeholder'] ?? 'Add a comment…').toString(),
      onAction: onAction,
    );
  }

  Widget _reactionPill(
    DesignTokens tok,
    Map r,
    String? barAction,
    dynamic basePayload,
  ) {
    final emoji = StateResolver.resolveString(r['emoji'] ?? r['icon'], state);
    final countRaw = StateResolver.resolve(r['count'], state);
    final count = countRaw is num
        ? countRaw
        : num.tryParse('${countRaw ?? ''}');
    final actionId = (r['action_id'] as String?) ?? barAction;
    return InkWell(
      onTap: actionId == null
          ? null
          : () {
              final payload = <String, dynamic>{};
              if (basePayload is Map) {
                payload.addAll(basePayload.cast<String, dynamic>());
              }
              payload['emoji'] = emoji;
              onAction?.call(actionId, payload);
            },
      borderRadius: tok.brFor('pill'),
      child: Container(
        padding: tok.padSymmetric(h: 'snug', v: 'xtight'),
        decoration: BoxDecoration(
          color: tok.surfaceInset,
          borderRadius: tok.brFor('pill'),
          border: Border.all(color: tok.hairline),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(emoji, style: const TextStyle(fontSize: 15)),
            if (count != null && count > 0) ...[
              SizedBox(width: tok.space('xtight')),
              Text(
                '$count',
                style: tok.bodyStyle(
                  'sm',
                  weight: 'semibold',
                  color: tok.textMuted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // Loose field lookup shared by Scoreboard/ChatThread so they bind straight to
  // provider/topic data without the AST having to rename fields.
  String _firstField(Map m, List<String> keys) {
    for (final k in keys) {
      final v = StateResolver.resolve(m[k], state);
      if (v != null && '$v'.isNotEmpty) return '$v';
    }
    return '';
  }

  // ==========================================================================
  // SCOREBOARD — live game cards (away vs home, scores, status). Field names are
  // matched loosely so it binds directly to the sports topic's shape.
  // ==========================================================================
  Widget _scoreboard(BuildContext context) {
    final tok = t(context);
    final games = StateResolver.resolveList(
      node['data_source'],
      state,
    ).whereType<Map>().toList();
    if (games.isEmpty) {
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }
    final actionId = node['action_id'] as String?;
    // COMPONENT-CONTRACT-PLAN §5: the scoreboard's look – a card a match
    // (the default), one line a match, or the first match large with the
    // rest as lines. The same matches, scores and taps in every look.
    final look = partPreset(node);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < games.length; i++)
          Padding(
            padding: EdgeInsets.only(bottom: tok.space(look == 'cards' || (look == 'hero' && i == 0) ? 'snug' : 'xtight')),
            child: _scoreCard(
              tok,
              games[i],
              actionId,
              look: switch (look) {
                'rows' => 'row',
                'hero' => i == 0 ? 'hero' : 'row',
                _ => 'card',
              },
            ),
          ),
      ],
    );
  }

  Widget _scoreCard(DesignTokens tok, Map g, String? actionId, {String look = 'card'}) {
    final home = _firstField(g, ['home_team', 'home', 'home_name']);
    final away = _firstField(g, ['away_team', 'away', 'away_name']);
    final hs = _firstField(g, ['home_score', 'home_pts', 'home_runs']);
    final as = _firstField(g, ['away_score', 'away_pts', 'away_runs']);
    final status = _firstField(g, ['status', 'state', 'status_detail']);
    final homeLogo = _firstField(g, ['home_logo', 'home_badge', 'home_crest']);
    final awayLogo = _firstField(g, ['away_logo', 'away_badge', 'away_crest']);
    // "game_time" is the sports topic's OWN field (an ISO timestamp) and was
    // missing from this list, so every provider-fed scoreboard silently dropped
    // its kickoff time. The rest are the loose aliases a hand-shaped list uses.
    final clock = _firstField(g, [
      'game_time',
      'clock',
      'time',
      'start_time',
      'airtime',
      'when',
    ]);
    final lower = status.toLowerCase();
    final isLive =
        lower.contains('live') ||
        lower.contains('progress') ||
        lower.contains('half') ||
        lower.contains('quarter');
    final isFinal =
        lower.contains('final') ||
        lower.contains('ft') ||
        lower.contains('ended');
    final statusText = status.isNotEmpty
        ? status
        : (clock.isNotEmpty ? clock : '');
    // When the kickoff time is a real timestamp, show it ALONGSIDE the status
    // instead of letting "SCHEDULED" stand alone saying nothing. Skipped once a
    // game is live (the status carries the clock) or final (a finished game's
    // start time is noise), and skipped when the status IS the clock already.
    final whenText = (isLive || isFinal || statusText == clock)
        ? ''
        : _formatGameTime(clock);
    final statusColor = isLive
        ? tok.toneColor('danger')
        : (isFinal ? tok.textMuted : tok.accentInk);

    Widget teamRow(String name, String score, String logo) => Padding(
      padding: EdgeInsets.symmetric(vertical: tok.space('xtight')),
      child: Row(
        children: [
          if (logo.isNotEmpty) ...[
            SizedBox(
              width: 22,
              height: 22,
              child: _netImage(
                logo,
                fit: BoxFit.contain,
                width: 22,
                height: 22,
                // A missing crest must never shift the row — both states are
                // the same empty 22px box.
                placeholder: const SizedBox.shrink(),
                error: const SizedBox.shrink(),
              ),
            ),
            SizedBox(width: tok.space('tight')),
          ],
          Expanded(
            child: Text(
              name,
              style: tok.bodyStyle('md', weight: 'semibold'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          SizedBox(width: tok.space('snug')),
          Text(score, style: look == 'hero' ? tok.statValueStyle(size: 40) : tok.headingStyle('h3')),
        ],
      ),
    );

    final hero = look == 'hero';
    final card = look == 'row'
        // ONE LINE A MATCH: the teams and the score, the status beside them.
        ? Container(
            padding: EdgeInsets.symmetric(vertical: tok.space('tight')),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: tok.hairline))),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '$away ${as.isEmpty ? '' : as} – ${hs.isEmpty ? '' : hs} $home'.replaceAll('  ', ' ').trim(),
                    maxLines: 2,
                    style: tok.bodyStyle('sm', weight: 'semibold'),
                  ),
                ),
                if (statusText.isNotEmpty || whenText.isNotEmpty) ...[
                  SizedBox(width: tok.space('tight')),
                  Text(
                    (statusText.isNotEmpty ? statusText : whenText).toUpperCase(),
                    style: tok.bodyStyle('xs', weight: 'bold', color: statusColor),
                  ),
                ],
              ],
            ),
          )
        : Container(
      padding: tok.pad(hero ? 'loose' : 'relaxed'),
      decoration: BoxDecoration(
        color: hero ? tok.toneSoft('accent') : tok.surface,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: hero ? tok.accent : tok.hairline, width: hero ? 1.5 : 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (statusText.isNotEmpty || whenText.isNotEmpty) ...[
            Row(
              children: [
                if (isLive) ...[
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: statusColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  SizedBox(width: tok.space('xtight')),
                ],
                if (statusText.isNotEmpty)
                  Text(
                    statusText.toUpperCase(),
                    style: tok.bodyStyle(
                      'xs',
                      weight: 'bold',
                      color: statusColor,
                    ),
                  ),
                if (whenText.isNotEmpty) ...[
                  const Spacer(),
                  Text(
                    whenText,
                    style: tok.bodyStyle(
                      'xs',
                      weight: 'semibold',
                      color: tok.textMuted,
                    ),
                  ),
                ],
              ],
            ),
            SizedBox(height: tok.space('tight')),
          ],
          teamRow(away, as, awayLogo),
          Divider(height: tok.space('snug'), color: tok.hairline),
          teamRow(home, hs, homeLogo),
        ],
      ),
    );
    if (actionId == null) return card;
    return InkWell(
      onTap: () => onAction?.call(
        actionId,
        StateResolver.resolve(node['action_payload'], state) ?? g,
      ),
      borderRadius: tok.brFor('card'),
      child: card,
    );
  }

  // An ISO timestamp -> "Today 7:10 PM" / "Sat 1:05 PM" / "Mar 3, 1:05 PM" in
  // the VIEWER's local zone (the provider sends UTC). A date with no time
  // component drops the clock rather than claiming a misleading "12:00 AM", and
  // anything unparseable — a provider that already sends a display string —
  // passes straight through untouched.
  String _formatGameTime(String raw) {
    if (raw.isEmpty) return '';
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return raw;
    final hasClock = raw.contains('T') || raw.contains(':');
    final local = parsed.toLocal();
    final now = DateTime.now();
    final days = DateTime(local.year, local.month, local.day)
        .difference(DateTime(now.year, now.month, now.day))
        .inDays;

    String day;
    if (days == 0) {
      day = 'Today';
    } else if (days == 1) {
      day = 'Tomorrow';
    } else if (days == -1) {
      day = 'Yesterday';
    } else if (days > 1 && days < 7) {
      day = DateFormat('EEE').format(local);
    } else {
      day = DateFormat('MMM d').format(local);
    }

    return hasClock ? '$day ${DateFormat('h:mm a').format(local)}' : day;
  }

  // ==========================================================================
  // CHATTHREAD — sender-aligned message bubbles. "me" (a value or $context path)
  // decides the side: messages from me are accent/right, others surface/left.
  // ==========================================================================
  Widget _chatThread(BuildContext context) {
    final tok = t(context);
    final msgs = StateResolver.resolveList(
      node['data_source'],
      state,
    ).whereType<Map>().toList();
    if (msgs.isEmpty) return const SizedBox.shrink();
    final me = StateResolver.resolveString(node['me'], state);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [for (final m in msgs) _chatBubble(tok, m, me)],
    );
  }

  Widget _chatBubble(DesignTokens tok, Map m, String me) {
    final sender = _firstField(m, ['sender', 'author', 'name', 'user']);
    final senderId = _firstField(m, ['sender_id', 'user_id', 'author_id']);
    final text = _firstField(m, ['text', 'content', 'message', 'body']);
    final time = _firstField(m, ['time', 'at', 'timestamp']);
    final mine =
        me.isNotEmpty && (senderId == me || (senderId.isEmpty && sender == me));
    final bg = mine ? tok.accent : tok.surfaceInset;
    final fg = mine ? tok.onAccent : tok.text;
    final metaFg = mine ? tok.onAccentMuted : tok.textMuted;
    return Padding(
      padding: EdgeInsets.only(bottom: tok.space('tight')),
      child: Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Container(
            padding: tok.padSymmetric(h: 'snug', v: 'tight'),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: tok.brFor('card'),
            ),
            child: Column(
              crossAxisAlignment: mine
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
              children: [
                if (!mine && sender.isNotEmpty)
                  Text(
                    sender,
                    style: tok.bodyStyle('xs', weight: 'bold', color: metaFg),
                  ),
                Text(text, style: tok.bodyStyle('md', color: fg)),
                if (time.isNotEmpty) ...[
                  SizedBox(height: tok.space('xtight')),
                  Text(time, style: tok.bodyStyle('xs', color: metaFg)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ==========================================================================
  // LEADERBOARD — ranked rows (rank badge, name, score), top-3 accented and the
  // current user ("me") highlighted. Binds to a list of {name, score, id?}.
  // ==========================================================================
  // A finish board (walk, Journey 35) reads a `time` and ranks the lowest
  // first: "58:41" is minutes and seconds, "1:02:10" hours too – counted as
  // seconds, never as the digits run together (5841 would rank behind 10210).
  static const _lbScoreFields = ['score', 'value', 'points', 'total', 'time'];

  double _lbScore(Map r) {
    final s = _firstField(r, _lbScoreFields).trim();
    final clock = RegExp(r'^(\d+):(\d{1,2})(?::(\d{1,2}))?$').firstMatch(s);
    if (clock != null) {
      final a = int.parse(clock.group(1)!), b = int.parse(clock.group(2)!);
      final c = clock.group(3);
      return c == null ? (a * 60 + b).toDouble() : (a * 3600 + b * 60 + int.parse(c)).toDouble();
    }
    return double.tryParse(s.replaceAll(RegExp(r'[^0-9.\-]'), '')) ?? 0;
  }

  // `sort` is the board's declared prop: "asc" (or "value_asc") puts the
  // lowest first – a race's fastest time. Anything else ranks highest first.
  bool get _lbAscending => const {'asc', 'value_asc'}.contains('${node['sort'] ?? ''}');

  // label_asc / label_desc (the doctrine's other two) order by name: an
  // alphabetical roll call, not a ranking. The score sort used to undo them.
  int _lbByLabel(Map a, Map b) {
    const names = ['name', 'title', 'label', 'team', 'player'];
    final c = _firstField(a, names).toLowerCase().compareTo(_firstField(b, names).toLowerCase());
    return '${node['sort']}' == 'label_desc' ? -c : c;
  }

  Widget _leaderboard(BuildContext context) {
    final tok = t(context);
    // Inline aggregation (`source` + group_by + sum) or a pre-aggregated
    // data_source. A leaderboard is the single most common reason to mint a
    // one-off array_group_agg key, so it gets the inline path first.
    final rows = List<Map>.from(_seriesRows());
    if (rows.isEmpty) {
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }
    final me = StateResolver.resolveString(node['me'], state);
    // A leaderboard RANKS: sort by score descending (so the highest is #1),
    // unless rows carry an explicit "rank" (then honor it ascending).
    if (rows.any((r) => r['rank'] != null)) {
      rows.sort((a, b) {
        final ra = _optDouble(a['rank']) ?? 0;
        final rb = _optDouble(b['rank']) ?? 0;
        return ra.compareTo(rb);
      });
    } else if (const {'label_asc', 'label_desc'}.contains('${node['sort'] ?? ''}')) {
      rows.sort(_lbByLabel);
    } else {
      rows.sort((a, b) => _lbAscending ? _lbScore(a).compareTo(_lbScore(b)) : _lbScore(b).compareTo(_lbScore(a)));
    }
    final out = <Widget>[];
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      final rankRaw = StateResolver.resolve(r['rank'], state);
      final rank = rankRaw is num ? rankRaw.toInt() : i + 1;
      final name = _firstField(r, ['name', 'title', 'label', 'team', 'player']);
      final rawScore = _firstField(r, _lbScoreFields);
      // The host's number format (Settings): money reads in the event's
      // currency, like every `| currency` on the page; plain is the default.
      final score = node['value_format'] == 'currency' && rawScore.isNotEmpty
          ? Formatters.apply(_lbScore(r), 'currency')
          : rawScore;
      final id = _firstField(r, ['id', 'user_id']);
      final isMe = me.isNotEmpty && (id == me || name == me);
      final top3 = rank <= 3;
      out.add(
        Container(
          margin: EdgeInsets.only(bottom: tok.space('tight')),
          padding: tok.pad('snug'),
          decoration: BoxDecoration(
            color: isMe ? tok.accentSoft : tok.surface,
            borderRadius: tok.brFor('control'),
            border: Border.all(color: isMe ? tok.accent : tok.hairline),
          ),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: top3 ? tok.accent : tok.surfaceInset,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '$rank',
                  style: tok.bodyStyle(
                    'sm',
                    weight: 'bold',
                    color: top3 ? tok.onAccent : tok.textMuted,
                  ),
                ),
              ),
              SizedBox(width: tok.space('snug')),
              Expanded(
                // Tooltip so an ellipsized name is still recoverable on
                // hover/long-press — the rank is meaningless if you can't
                // tell WHO holds it. Ephemeral by nature: renderer-owned,
                // never synced.
                child: Tooltip(
                  message: name,
                  waitDuration: const Duration(milliseconds: 400),
                  child: Text(
                    name,
                    style: tok.bodyStyle(
                      'md',
                      weight: isMe ? 'bold' : 'semibold',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              Text(score, style: tok.headingStyle('h4')),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: out,
    );
  }

  // ==========================================================================
  // POLL — tappable options with live result bars. data_source is a list of
  // {label, votes}; a tap fires action_id with {id} so the action bumps votes.
  // ==========================================================================
  Widget _poll(BuildContext context) {
    final tok = t(context);
    final opts = StateResolver.resolveList(
      node['data_source'],
      state,
    ).whereType<Map>().toList();
    if (opts.isEmpty) {
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }
    final actionId = node['action_id'] as String?;
    num total = 0;
    for (final o in opts) {
      final v = StateResolver.resolve(
        o['votes'] ?? o['count'] ?? o['value'],
        state,
      );
      if (v is num) total += v;
    }
    final out = <Widget>[];
    for (final o in opts) {
      final label = _firstField(o, ['label', 'text', 'name', 'option']);
      final id = _firstField(o, ['id', 'value', 'label']);
      final vRaw = StateResolver.resolve(
        o['votes'] ?? o['count'] ?? o['value'],
        state,
      );
      final votes = vRaw is num ? vRaw : 0;
      final pct = total > 0 ? (votes / total).toDouble() : 0.0;
      out.add(
        Padding(
          padding: EdgeInsets.only(bottom: tok.space('tight')),
          child: InkWell(
            onTap: actionId == null
                ? null
                : () => onAction?.call(actionId, {'id': id, 'option': label}),
            borderRadius: tok.brFor('control'),
            child: LayoutBuilder(
              builder: (ctx, c) {
                final w = c.maxWidth;
                return Stack(
                  children: [
                    Container(
                      height: 46,
                      width: w,
                      decoration: BoxDecoration(
                        color: tok.surfaceInset,
                        borderRadius: tok.brFor('control'),
                      ),
                    ),
                    Container(
                      height: 46,
                      width: (w * pct).clamp(0.0, w),
                      decoration: BoxDecoration(
                        color: tok.accentSoft,
                        borderRadius: tok.brFor('control'),
                      ),
                    ),
                    Positioned.fill(
                      child: Padding(
                        padding: tok.padSymmetric(h: 'snug'),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                label,
                                style: tok.bodyStyle('md', weight: 'semibold'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Text(
                              '${(pct * 100).round()}%',
                              style: tok.bodyStyle(
                                'sm',
                                weight: 'bold',
                                color: tok.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: out,
    );
  }

  // ==========================================================================
  // TICKERSTRIP — horizontal row of symbol/price/change pills, change colored
  // green/red by sign. Binds to a markets watchlist shape.
  // ==========================================================================
  Widget _tickerStrip(BuildContext context) {
    final tok = t(context);
    final items = StateResolver.resolveList(
      node['data_source'],
      state,
    ).whereType<Map>().toList();
    if (items.isEmpty) return const SizedBox.shrink();
    final pills = <Widget>[];
    for (final it in items) {
      final symbol = _firstField(it, ['symbol', 'ticker', 'name', 'label']);
      final price = _firstField(it, ['price', 'value', 'last']);
      final chRaw = StateResolver.resolve(
        it['change'] ?? it['change_pct'] ?? it['delta'],
        state,
      );
      final chStr = _firstField(it, ['change', 'change_pct', 'delta']);
      final chNum = chRaw is num
          ? chRaw
          : num.tryParse(chStr.replaceAll('%', '').replaceAll('+', ''));
      final up = chNum == null || chNum >= 0;
      final col = chNum == null
          ? tok.textMuted
          : (up ? tok.toneColor('success') : tok.toneColor('danger'));
      pills.add(
        Container(
          margin: EdgeInsets.only(right: tok.space('tight')),
          padding: tok.padSymmetric(h: 'snug', v: 'xtight'),
          decoration: BoxDecoration(
            color: tok.surfaceInset,
            borderRadius: tok.brFor('pill'),
            border: Border.all(color: tok.hairline),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(symbol, style: tok.bodyStyle('sm', weight: 'bold')),
              SizedBox(width: tok.space('xtight')),
              if (price.isNotEmpty)
                Text(price, style: tok.bodyStyle('sm', color: tok.textMuted)),
              if (chStr.isNotEmpty) ...[
                SizedBox(width: tok.space('xtight')),
                Icon(
                  up ? Icons.arrow_drop_up : Icons.arrow_drop_down,
                  size: 16,
                  color: col,
                ),
                Text(
                  chStr.replaceAll('+', '').replaceAll('-', ''),
                  style: tok.bodyStyle('sm', weight: 'semibold', color: col),
                ),
              ],
            ],
          ),
        ),
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: pills),
    );
  }

  // ==========================================================================
  // FUNNEL — descending centered bars for stage values (sales/conversion).
  // data_source is a list of {label, value}.
  // ==========================================================================
  Widget _funnel(BuildContext context) {
    final tok = t(context);
    // A funnel is an aggregation by stage; `labels` is how the author pins the
    // stage ORDER (and keeps an empty stage visible as 0 instead of vanishing).
    final stages = _seriesRows();
    if (stages.isEmpty) {
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }
    num maxV = 0;
    for (final st in stages) {
      final v = StateResolver.resolve(st['value'] ?? st['count'], state);
      if (v is num && v > maxV) maxV = v;
    }
    if (maxV == 0) maxV = 1;
    return LayoutBuilder(
      builder: (ctx, c) {
        final w = c.maxWidth;
        final out = <Widget>[];
        for (final st in stages) {
          final label = _firstField(st, ['label', 'name', 'stage']);
          final vRaw = StateResolver.resolve(st['value'] ?? st['count'], state);
          final v = vRaw is num ? vRaw : 0;
          final pct = (v / maxV).toDouble().clamp(0.12, 1.0);
          out.add(
            Padding(
              padding: EdgeInsets.only(bottom: tok.space('tight')),
              child: Center(
                child: Container(
                  // RENDER-PLAN: the smallest stage drew at 12% of the band —
                  // 31px on a phone, less than its own padding and value, so
                  // it overflowed. A floor keeps the label and number legible;
                  // the bars above it still read as a funnel.
                  width: (w * pct).clamp(w < 96 ? w : 96, w).toDouble(),
                  padding: tok.pad('snug'),
                  decoration: BoxDecoration(
                    color: tok.accentSoft,
                    borderRadius: tok.brFor('control'),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(
                          label,
                          style: tok.bodyStyle('sm', weight: 'semibold'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      SizedBox(width: tok.space('snug')),
                      // The count never truncates; at the largest text it
                      // shrinks inside the bar instead of pushing out of it.
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('$v', style: tok.bodyStyle('sm', weight: 'bold')),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }
        return Column(children: out);
      },
    );
  }

  // ==========================================================================
  // WEATHERCARD — current conditions + a forecast strip. data_source binds to a
  // weather object {temp, condition, location, icon, forecast:[...]}.
  // ==========================================================================
  // The weather topic already formats temps WITH a unit ("78°F", high "82°"),
  // but a bare-number fallback ("78") needs the degree glyph. Append ° only when
  // the value carries no degree/unit already — otherwise we render "78°F°".
  String _degree(String v) {
    if (v.isEmpty) return v;
    final last = v[v.length - 1];
    if (v.contains('°') || last == 'F' || last == 'C' || last == 'K') return v;
    return '$v°';
  }

  /// AirQualityCard: the air_quality topic's OBJECT rendered in one node —
  /// big AQI + category-toned badge, dominant pollutant / PM2.5 / UV / pollen
  /// chips when present. Quiet fetching line before data lands. NEVER
  /// hand-built from Card+Heading+Text over the raw fields.
  Widget _airQualityCard(BuildContext context) {
    final tok = t(context);
    final a = StateResolver.resolve(node['data_source'], state);
    if (a is! Map) return const SizedBox.shrink();
    final aqi = _firstField(a, ['aqi', 'us_aqi', 'european_aqi']);
    final category = _firstField(a, ['category', 'level']);
    final city = StateResolver.resolveString(node['title'], state).isNotEmpty
        ? StateResolver.resolveString(node['title'], state)
        : _firstField(a, ['city', 'location', 'name']);
    final hasData = aqi.isNotEmpty || category.isNotEmpty;

    String tone;
    final cat = category.toLowerCase();
    if (cat.contains('good')) {
      tone = 'success';
    } else if (cat.contains('moderate') || cat.contains('fair')) {
      tone = 'warning';
    } else if (cat.contains('unhealthy') ||
        cat.contains('poor') ||
        cat.contains('hazard') ||
        cat.contains('severe') ||
        cat.contains('extreme')) {
      tone = 'danger';
    } else {
      tone = 'neutral';
    }

    Widget chip(String label, String value) => Container(
      padding: EdgeInsets.symmetric(
        horizontal: tok.space('tight'),
        vertical: tok.space('xtight') * 0.8,
      ),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('pill'),
      ),
      child: Text(
        '$label $value',
        style: tok.bodyStyle('xs', color: tok.textMuted),
      ),
    );

    final dominant = _firstField(a, ['dominant']);
    final pm25 = _firstField(a, ['pm2_5']);
    final uv = _firstField(a, ['uv_level', 'uv_index']);
    final pollen = _firstField(a, ['pollen_level']);
    final asOf = _firstField(a, ['as_of']);

    // COMPONENT-CONTRACT-PLAN §5: the card's look – the card (the default),
    // one line, or the reading large. The same reading in every look.
    final look = partPreset(node);
    if (hasData && look == 'strip') {
      return Container(
        padding: tok.pad('snug'),
        decoration: BoxDecoration(
          color: tok.surface,
          borderRadius: tok.brFor('card'),
          border: Border.all(color: tok.hairline),
        ),
        child: _inlineRun(tok, [
          Text('AQI ${aqi.isEmpty ? '–' : aqi}', style: tok.bodyStyle('md', weight: 'bold', color: tok.toneInk(tone))),
          if (category.isNotEmpty) Text(category, style: tok.bodyStyle('sm')),
          if (city.isNotEmpty) Text(city, style: tok.bodyStyle('xs', color: tok.textFaint)),
        ]),
      );
    }
    if (hasData && look == 'big') {
      return Container(
        width: double.infinity,
        padding: tok.pad('loose'),
        decoration: BoxDecoration(
          color: tok.toneSoft(tone),
          borderRadius: tok.brFor('card'),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(city.isEmpty ? 'Air quality' : city, textAlign: TextAlign.center, style: tok.headingStyle('h4')),
            Text(aqi.isEmpty ? '–' : aqi, style: tok.statValueStyle(size: 64, color: tok.toneInk(tone))),
            if (category.isNotEmpty) Text(category, textAlign: TextAlign.center, style: tok.bodyStyle('lg', weight: 'semibold')),
            if (asOf.isNotEmpty) Text(asOf, style: tok.bodyStyle('xs', color: tok.textFaint)),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, cons) => Container(
        width: cons.maxWidth.isFinite ? cons.maxWidth : null,
        padding: tok.pad('relaxed'),
        decoration: BoxDecoration(
          color: tok.surface,
          borderRadius: tok.brFor('card'),
          border: Border.all(color: tok.hairline),
          boxShadow: tok.elevation(1),
        ),
        // RENDER-PLAN part 2: the weather card's loading line, fixed in part 1,
        // had a twin here that nothing drew at large text until 3.1x.
        child: !hasData
            ? _inlineRun(tok, [
                const Text('🌬️', style: TextStyle(fontSize: 28)),
                Text(
                  'Checking the air…',
                  style: tok.bodyStyle('sm', color: tok.textMuted),
                ),
              ])
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          city.isEmpty ? 'Air quality' : city,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tok.headingStyle('h4'),
                        ),
                      ),
                      if (asOf.isNotEmpty)
                        Text(
                          asOf,
                          style: tok.bodyStyle('xs', color: tok.textFaint),
                        ),
                    ],
                  ),
                  SizedBox(height: tok.space('snug')),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Text(
                        aqi.isEmpty ? '–' : aqi,
                        style: tok.statValueStyle(size: 44),
                      ),
                      SizedBox(width: tok.space('snug')),
                      // Category can run long ("Unhealthy for Sensitive
                      // Groups") — flex + ellipsis so it can't overflow.
                      if (category.isNotEmpty)
                        Flexible(
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: tok.space('snug'),
                              vertical: tok.space('xtight'),
                            ),
                            decoration: Variants.badgeDecoration(
                              tok,
                              'soft',
                              tone,
                            ),
                            child: Text(
                              category,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                fontFamily: tok.bodyFamily,
                                color: Variants.badgeTextColor(
                                  tok,
                                  'soft',
                                  tone,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (dominant.isNotEmpty ||
                      pm25.isNotEmpty ||
                      uv.isNotEmpty ||
                      pollen.isNotEmpty) ...[
                    SizedBox(height: tok.space('snug')),
                    Wrap(
                      spacing: tok.space('xtight'),
                      runSpacing: tok.space('xtight'),
                      children: [
                        if (dominant.isNotEmpty) chip('Main:', dominant),
                        if (pm25.isNotEmpty) chip('PM2.5', pm25),
                        if (uv.isNotEmpty) chip('UV', uv),
                        if (pollen.isNotEmpty) chip('Pollen', pollen),
                      ],
                    ),
                  ],
                ],
              ),
      ),
    );
  }

  /// StandingsTable: the sports standings payload in one node — rank, badge +
  /// team, P/GD/Pts columns, W-D-L form chips, zone-toned rank stripe
  /// (promotion/champions → success, relegation → danger). "me" highlights a
  /// team row. NEVER hand-build a standings Table with hand-picked columns.
  Widget _standingsTable(BuildContext context) {
    final tok = t(context);
    final rows = StateResolver.resolveList(
      node['data_source'],
      state,
    ).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    if (rows.isEmpty) {
      if (_pendingSource(context, node['data_source'])) {
        return _skeletonRows(tok);
      }
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }
    final limit = _optInt(node['limit']);
    final shown = (limit != null && limit > 0 && rows.length > limit)
        ? rows.sublist(0, limit)
        : rows;
    final me = StateResolver.resolveString(node['me'], state).toLowerCase();
    final title = StateResolver.resolveString(node['title'], state);

    String zoneTone(Map r) {
      final z = '${r['zone'] ?? ''}'.toLowerCase();
      if (z.contains('promot') ||
          z.contains('champion') ||
          z.contains('playoff')) {
        return 'success';
      }
      if (z.contains('relegat')) return 'danger';
      return 'neutral';
    }

    Widget formChips(String form) {
      final letters = form
          .toUpperCase()
          .split('')
          .where((c) => 'WDL'.contains(c))
          .toList();
      if (letters.isEmpty) return const SizedBox.shrink();
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final c in letters.take(5))
            Container(
              width: 16,
              height: 16,
              margin: const EdgeInsets.only(left: 2),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tok.toneColor(
                  c == 'W' ? 'success' : (c == 'L' ? 'danger' : 'neutral'),
                ),
                shape: BoxShape.circle,
              ),
              child: Text(
                c,
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  color: tok.onTone(
                    c == 'W' ? 'success' : (c == 'L' ? 'danger' : 'neutral'),
                  ),
                ),
              ),
            ),
        ],
      );
    }

    Widget cellNum(String v, {bool strong = false, double width = 30}) => SizedBox(
      width: width,
      child: Text(
        v,
        textAlign: TextAlign.right,
        style: tok.bodyStyle(
          'xs',
          weight: strong ? 'bold' : 'normal',
          color: strong ? tok.textStrong : tok.textMuted,
        ),
      ),
    );

    Widget rowW(Map r, int i) {
      final rank = '${r['rank'] ?? i + 1}';
      final team = _firstField(r, ['team', 'name']);
      final badge = _firstField(r, ['badge', 'logo']);
      final form = _firstField(r, ['form']);
      final tone = zoneTone(r);
      final mine = me.isNotEmpty && team.toLowerCase() == me;
      return Container(
        padding: EdgeInsets.symmetric(
          horizontal: tok.space('snug'),
          vertical: tok.space('tight'),
        ),
        decoration: BoxDecoration(
          color: mine ? tok.accentSoft : Colors.transparent,
          border: Border(
            left: BorderSide(
              color: tone == 'neutral'
                  ? Colors.transparent
                  : tok.toneColor(tone),
              width: 3,
            ),
          ),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 22,
              child: Text(
                rank,
                style: tok.bodyStyle(
                  'xs',
                  weight: 'semibold',
                  color: tok.textMuted,
                ),
              ),
            ),
            if (badge.isNotEmpty) ...[
              Text(badge, style: const TextStyle(fontSize: 14)),
              SizedBox(width: tok.space('xtight')),
            ],
            Expanded(
              child: Text(
                team,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tok.bodyStyle(
                  'sm',
                  weight: mine ? 'bold' : 'medium',
                ),
              ),
            ),
            if (form.isNotEmpty) formChips(form),
            SizedBox(width: tok.space('tight')),
            cellNum('${r['played'] ?? ''}'),
            cellNum('${r['goal_diff'] ?? ''}'),
            cellNum('${r['points'] ?? ''}', strong: true),
          ],
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: tok.surface,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.hairline),
        boxShadow: tok.elevation(1),
      ),
      padding: EdgeInsets.symmetric(vertical: tok.space('tight')),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tok.space('snug'),
              vertical: tok.space('xtight'),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title.isEmpty ? 'Standings' : title,
                    style: tok.headingStyle('h4'),
                  ),
                ),
                cellNum('P'),
                cellNum('GD'),
                cellNum('Pts'),
              ],
            ),
          ),
          for (var i = 0; i < shown.length; i++) rowW(shown[i], i),
        ],
      ),
    );
  }

  /// MarketCard: ONE symbol's quote from the markets topic in one node —
  /// symbol/name header, big price, change pill toned by direction, market
  /// state. For a multi-symbol strip use TickerStrip; for a trend line pair
  /// with a Sparkline on the history fetch. NEVER hand-built from
  /// Card+Heading+Text over the raw quote fields.
  Widget _marketCard(BuildContext context) {
    final tok = t(context);
    final q = StateResolver.resolve(node['data_source'], state);
    if (q is! Map) return const SizedBox.shrink();
    final symbol = _firstField(q, ['symbol', 'ticker']);
    final name = _firstField(q, ['name']);
    final price = _firstField(q, ['price']);
    final change = _firstField(q, ['change']);
    final changePct = _firstField(q, ['change_pct', 'change_percent']);
    final direction = _firstField(q, ['direction']).toLowerCase();
    final marketState = _firstField(q, ['market_state']);
    final hasData = symbol.isNotEmpty || price.isNotEmpty;

    final raw = q['change_raw'] ?? q['change'];
    final rawNum = raw is num ? raw.toDouble() : double.tryParse('$raw');
    final up = direction.contains('up') || (rawNum != null && rawNum > 0);
    final down = direction.contains('down') || (rawNum != null && rawNum < 0);
    final tone = up ? 'success' : (down ? 'danger' : 'neutral');
    final changeText = [
      change,
      if (changePct.isNotEmpty) '($changePct)',
    ].where((s) => s.isNotEmpty).join(' ');

    return LayoutBuilder(
      builder: (context, cons) => Container(
        width: cons.maxWidth.isFinite ? cons.maxWidth : null,
        padding: tok.pad('relaxed'),
        decoration: BoxDecoration(
          color: tok.surface,
          borderRadius: tok.brFor('card'),
          border: Border.all(color: tok.hairline),
          boxShadow: tok.elevation(1),
        ),
        // RENDER-PLAN: same loading line as the weather card, same fix.
        child: !hasData
            ? _inlineRun(tok, [
                const Text('📈', style: TextStyle(fontSize: 28)),
                Text(
                  'Fetching the latest quote…',
                  style: tok.bodyStyle('sm', color: tok.textMuted),
                ),
              ])
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        symbol,
                        style: tok.headingStyle('h4'),
                      ),
                      if (name.isNotEmpty) ...[
                        SizedBox(width: tok.space('tight')),
                        Expanded(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: tok.bodyStyle('xs', color: tok.textMuted),
                          ),
                        ),
                      ] else
                        const Spacer(),
                      if (marketState.isNotEmpty)
                        Text(
                          marketState,
                          style: tok.bodyStyle('xs', color: tok.textFaint),
                        ),
                    ],
                  ),
                  SizedBox(height: tok.space('snug')),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      // Scale the big price down before it can overflow a
                      // narrow card; the change pill keeps its natural size.
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            price.isEmpty ? '–' : price,
                            style: tok.statValueStyle(size: 40),
                          ),
                        ),
                      ),
                      SizedBox(width: tok.space('snug')),
                      if (changeText.isNotEmpty)
                        Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: tok.space('snug'),
                            vertical: tok.space('xtight'),
                          ),
                          decoration: Variants.badgeDecoration(
                            tok,
                            'soft',
                            tone,
                          ),
                          child: Text(
                            '${up
                                ? '▲ '
                                : down
                                    ? '▼ '
                                    : ''}$changeText',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              fontFamily: tok.bodyFamily,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                              color: Variants.badgeTextColor(tok, 'soft', tone),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
      ),
    );
  }

  Widget _weatherCard(BuildContext context) {
    final tok = t(context);
    final w = StateResolver.resolve(node['data_source'], state);
    if (w is! Map) return const SizedBox.shrink();
    final temp = _firstField(w, ['temp', 'temperature', 'current_temp']);
    final cond = _firstField(w, ['condition', 'summary', 'description']);
    final loc = _firstField(w, ['location', 'city', 'name', 'place']);
    final emoji = _firstField(w, ['icon', 'emoji']);
    final forecast = (w['forecast'] as List?)?.whereType<Map>().toList() ?? [];
    // LIVE-DATA-PLAN §1: on an event with a date the server points the read at
    // that day and says which day it is ("Saturday's forecast", "How it was").
    // Old payloads carry no label and render exactly as before.
    final forLabel = _firstField(w, ['for_label']);
    final hasData =
        temp.isNotEmpty ||
        cond.isNotEmpty ||
        loc.isNotEmpty ||
        forecast.isNotEmpty;
    // COMPONENT-CONTRACT-PLAN §5: the card's look – the card (the default),
    // one line, or the temperature large. The same reading in every look.
    final look = partPreset(node);
    if (hasData && look == 'strip') {
      return Container(
        padding: tok.pad('snug'),
        decoration: BoxDecoration(color: tok.accentSoft, borderRadius: tok.brFor('card')),
        child: _inlineRun(tok, [
          if (forLabel.isNotEmpty) Text(forLabel, style: tok.bodyStyle('sm', weight: 'semibold', color: tok.accentInk)),
          if (emoji.isNotEmpty) Text(emoji, style: const TextStyle(fontSize: 22)),
          if (temp.isNotEmpty) Text(_degree(temp), style: tok.bodyStyle('lg', weight: 'bold')),
          if (cond.isNotEmpty) Text(cond, style: tok.bodyStyle('sm', color: tok.textMuted)),
          if (loc.isNotEmpty) Text(loc, style: tok.bodyStyle('xs', color: tok.textFaint)),
        ]),
      );
    }
    if (hasData && look == 'big') {
      return Container(
        width: double.infinity,
        padding: tok.pad('loose'),
        decoration: BoxDecoration(color: tok.accentSoft, borderRadius: tok.brFor('card')),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (forLabel.isNotEmpty) Text(forLabel.toUpperCase(), style: tok.headingStyle('overline', color: tok.accentInk)),
            if (loc.isNotEmpty) Text(loc, textAlign: TextAlign.center, style: tok.headingStyle('h4')),
            if (emoji.isNotEmpty) Text(emoji, style: const TextStyle(fontSize: 56)),
            if (temp.isNotEmpty) Text(_degree(temp), style: tok.statValueStyle(size: 64)),
            if (cond.isNotEmpty) Text(cond, textAlign: TextAlign.center, style: tok.bodyStyle('lg', color: tok.textMuted)),
          ],
        ),
      );
    }
    // Fill the available column width (a bare Column with a horizontal forecast
    // scroller otherwise hugs its content and renders narrower than sibling
    // rows). When no data has loaded yet, show a quiet loading line instead of a
    // blank tinted box.
    return LayoutBuilder(
      builder: (context, cons) => Container(
        width: cons.maxWidth.isFinite ? cons.maxWidth : null,
        padding: tok.pad('relaxed'),
        decoration: BoxDecoration(
          color: tok.accentSoft,
          borderRadius: tok.brFor('card'),
        ),
        // RENDER-PLAN: the loading line used a Row whose text could not
        // shrink, so at 1.5x text every event with a weather card overflowed
        // its own card before a forecast even arrived. It wraps now.
        child: !hasData
            ? _inlineRun(tok, [
                const Text('🌤️', style: TextStyle(fontSize: 28)),
                Text(
                  'Fetching current conditions…',
                  style: tok.bodyStyle('sm', color: tok.textMuted),
                ),
              ])
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (forLabel.isNotEmpty) ...[
                    Text(
                      forLabel.toUpperCase(),
                      style: tok.headingStyle('overline', color: tok.accentInk),
                    ),
                    SizedBox(height: tok.space('xtight')),
                  ],
                  if (loc.isNotEmpty) Text(loc, style: tok.headingStyle('h4')),
                  SizedBox(height: tok.space('snug')),
                  // Wrap, not Row: in a narrow card the condition label used
                  // to live in an Expanded that could be squeezed to a few
                  // pixels beside the emoji + display-size temperature and
                  // wrap letter-by-letter ("R/a/i/n" stacked vertically).
                  // With Wrap the label flows below the temperature as a
                  // whole word when there isn't room beside it.
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: tok.space('normal'),
                    runSpacing: tok.space('xtight'),
                    children: [
                      if (emoji.isNotEmpty)
                        Text(emoji, style: const TextStyle(fontSize: 44)),
                      if (temp.isNotEmpty)
                        Text(
                          _degree(temp),
                          style: tok.headingStyle('display2'),
                        ),
                      if (cond.isNotEmpty)
                        Text(
                          cond,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: tok.bodyStyle('lg', color: tok.textMuted),
                        ),
                    ],
                  ),
                  if (forecast.isNotEmpty) ...[
                    SizedBox(height: tok.space('normal')),
                    Builder(
                      builder: (context) {
                        // The event's own day is marked in the strip, so a host
                        // weighing a move can read it against its neighbours.
                        Widget dayCol(Map d) => Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _firstField(d, [
                                'day_name',
                                'day',
                                'date',
                                'label',
                              ]),
                              style: tok.bodyStyle(
                                'xs',
                                weight: 'semibold',
                                color: d['is_event_day'] == true
                                    ? tok.accentInk
                                    : tok.textMuted,
                              ),
                            ),
                            SizedBox(height: tok.space('xtight')),
                            Text(
                              _firstField(d, ['icon', 'emoji']),
                              style: const TextStyle(fontSize: 20),
                            ),
                            SizedBox(height: tok.space('xtight')),
                            Text(
                              _degree(
                                _firstField(d, ['high', 'hi', 'max', 'temp']),
                              ),
                              style: tok.bodyStyle('sm', weight: 'bold'),
                            ),
                            Text(
                              _degree(_firstField(d, ['low', 'lo', 'min'])),
                              style: tok.bodyStyle('xs', color: tok.textFaint),
                            ),
                          ],
                        );
                        // Wide enough for every day to share the row → spread them across
                        // the full card width (Expanded columns) so the card doesn't sit
                        // half-empty. On a narrow card, keep the horizontal scroller so
                        // nothing gets crushed.
                        final canSpread =
                            cons.maxWidth.isFinite &&
                            cons.maxWidth >= forecast.length * 56;
                        if (canSpread) {
                          return Row(
                            children: [
                              for (final d in forecast)
                                Expanded(child: dayCol(d)),
                            ],
                          );
                        }
                        return SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final d in forecast)
                                Padding(
                                  padding: EdgeInsets.only(
                                    right: tok.space('normal'),
                                  ),
                                  child: dayCol(d),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                ],
              ),
      ),
    );
  }

  // ========================================================================
  // LOCALTIME — a live, renderer-owned clock for a weather/geocode result.
  // Only the zone metadata is data; the ticking current instant is ephemeral
  // per client and must never be synchronized through the AST state.
  // ========================================================================
  Widget _localTime(BuildContext context) {
    final tok = t(context);
    final source = StateResolver.resolve(node['data_source'], state);
    final data = source is Map
        ? Map<String, dynamic>.from(source)
        : const <String, dynamic>{};
    return _LocalTimeCard(
      tok: tok,
      data: data,
      label: StateResolver.resolveString(node['label'], state),
      format: node['format']?.toString() == '24h' ? '24h' : '12h',
      showDate: node['show_date'] != false,
      tone: node['tone']?.toString() ?? 'accent2',
    );
  }

  // ==========================================================================
  // SPARKLINE — a compact inline trend line (no axes). data_source is a list of
  // numbers (or {value} records). For dense tables/cards where Chart is too big.
  // ==========================================================================
  Widget _sparkline(BuildContext context) {
    final tok = t(context);
    // `source` + bucket/group_by aggregates in place; data_source still takes a
    // bare list of numbers or {value} rows.
    final List<dynamic> raw = node['source'] != null
        ? (_seriesSource(node) ?? const [])
        : StateResolver.resolveList(node['data_source'], state);
    final values = <double>[];
    for (final v in raw) {
      if (v is num) {
        values.add(v.toDouble());
      } else if (v is Map) {
        final n = v['value'] ?? v['y'] ?? v['price'];
        if (n is num) values.add(n.toDouble());
      } else {
        final n = num.tryParse('$v');
        if (n != null) values.add(n.toDouble());
      }
    }
    if (values.length < 2) return const SizedBox.shrink();
    final tone = node['tone'] as String? ?? 'accent';
    final height = _optDouble(node['height']) ?? 36;
    return SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(
        painter: _SparklinePainter(values, tok.toneColor(tone)),
      ),
    );
  }

  // Scannable QR of any text/URL. Bind `data` to "$context.public_url" to print
  // the app's own share link for a physical micro-event. Always painted on a
  // white plate so it scans reliably in any theme.
  Widget _qrCode(BuildContext context) {
    final tok = t(context);
    final data = StateResolver.resolveString(node['data'], state);
    if (data.isEmpty) return const SizedBox.shrink();

    final size = _optDouble(node['size']) ?? 180.0;
    final caption = node['caption'];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
          ),
          child: QrImageView(
            data: data,
            version: QrVersions.auto,
            size: size,
            backgroundColor: Colors.white,
            gapless: true,
          ),
        ),
        if (caption != null) ...[
          SizedBox(height: tok.space('snug')),
          Text(
            StateResolver.resolveString(caption, state),
            style: tok.bodyStyle(
              'sm',
              color: tok.mutedContent(SurfaceScope.of(context)),
            ),
          ),
        ],
      ],
    );
  }

  // ==========================================================================
  // CAROUSEL — one child page at a time with prev/next arrows and tappable dots
  // (index is ephemeral). Pages are the node's children.
  // ==========================================================================
  Widget _carousel(BuildContext context) {
    final tok = t(context);
    final template = node['template'];
    final ds = node['data_source'];

    // DATA MODE — data_source + template page over ROWS, exactly like List
    // rows (each page renders the template with the row under $item and the
    // declared iterator name). Without this, a data-bound carousel silently
    // rendered only its static children: the user's saved rows landed in
    // $state and never appeared anywhere ("Save Quote does nothing").
    if (template is Map && ds != null) {
      final data = _shapeRows(StateResolver.resolveList(ds, state));
      final iterator = node['iterator'] as String? ?? 'item';
      if (data.isEmpty) {
        if (_pendingSource(context, ds)) return _skeletonRows(tok, rows: 1);
        return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
      }
      final idxKey = '$path#carousel';
      var idx = ephemeral.get<int>(idxKey, 0);
      if (idx < 0) idx = 0;
      if (idx >= data.length) idx = data.length - 1;
      final rowState = Map<String, dynamic>.from(state);
      final rowValue = data[idx] is Map
          ? Map<String, dynamic>.from(data[idx] as Map)
          : {'value': data[idx]};
      rowState['\$item'] = rowValue;
      rowState['\$$iterator'] = rowValue;
      final page = _RenderNode(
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
        path: '$path/$iterator[$idx]',
      );
      return _carouselShell(context, tok, page, data.length, idx, idxKey);
    }

    final pages = (node['children'] as List?)?.whereType<Map>().toList() ?? [];
    if (pages.isEmpty) return const SizedBox.shrink();
    final idxKey = '$path#carousel';
    var idx = ephemeral.get<int>(idxKey, 0);
    if (idx < 0) idx = 0;
    if (idx >= pages.length) idx = pages.length - 1;
    return _carouselShell(
      context,
      tok,
      _child(context, pages[idx], idx),
      pages.length,
      idx,
      idxKey,
    );
  }

  // Shared chrome for both carousel modes: the current page above a
  // prev/dots/next bar. Many-page data carousels collapse the dots into a
  // "3 / 40" counter so 40 saved rows don't render 40 dots.
  Widget _carouselShell(
    BuildContext context,
    DesignTokens tok,
    Widget page,
    int count,
    int idx,
    String idxKey,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        page,
        SizedBox(height: tok.space('snug')),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              onPressed: idx > 0 ? () => ephemeral.set(idxKey, idx - 1) : null,
              icon: Icon(Icons.chevron_left, color: tok.textMuted),
            ),
            if (count > 10)
              Text('${idx + 1} / $count', style: tok.bodyStyle('sm'))
            else
              for (var i = 0; i < count; i++)
                GestureDetector(
                  onTap: () => ephemeral.set(idxKey, i),
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    width: i == idx ? 9 : 7,
                    height: i == idx ? 9 : 7,
                    decoration: BoxDecoration(
                      color: i == idx ? tok.accent : tok.border,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            IconButton(
              onPressed: idx < count - 1
                  ? () => ephemeral.set(idxKey, idx + 1)
                  : null,
              icon: Icon(Icons.chevron_right, color: tok.textMuted),
            ),
          ],
        ),
      ],
    );
  }

  bool _isDone(Map it) {
    final d = it['done'] ?? it['checked'] ?? it['complete'];
    return d == true || d == 'true' || d == 1;
  }

  // ==========================================================================
  // CHECKLIST — items with a completion progress bar; tap toggles done (fires
  // action_id with the item id so an action persists it). data_source is a list
  // of {id, label, done}.
  // ==========================================================================
  Widget _checklist(BuildContext context) {
    final tok = t(context);
    final items = _shapeRows(
        StateResolver.resolveList(node['data_source'], state),
    ).whereType<Map>().toList();
    if (items.isEmpty) return const SizedBox.shrink();
    final actionId = node['action_id'] as String?;
    final total = items.length;
    var done = 0;
    for (final it in items) {
      if (_isDone(it)) done++;
    }
    final pct = total > 0 ? done / total : 0.0;
    final out = <Widget>[
      Padding(
        padding: EdgeInsets.only(bottom: tok.space('snug')),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '$done of $total done',
                  style: tok.bodyStyle(
                    'sm',
                    weight: 'semibold',
                    color: tok.textMuted,
                  ),
                ),
                Text(
                  '${(pct * 100).round()}%',
                  style: tok.bodyStyle('sm', weight: 'bold', color: tok.accentInk),
                ),
              ],
            ),
            SizedBox(height: tok.space('xtight')),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: pct,
                minHeight: 6,
                backgroundColor: tok.surfaceInset,
                valueColor: AlwaysStoppedAnimation(tok.accent),
              ),
            ),
          ],
        ),
      ),
    ];
    for (final it in items) {
      final id = _firstField(it, ['id']);
      final label = _firstField(it, ['label', 'title', 'text', 'name']);
      final isDone = _isDone(it);
      out.add(
        InkWell(
          onTap: actionId == null
              ? null
              : () => onAction?.call(actionId, id.isEmpty ? it : id),
          borderRadius: tok.brFor('control'),
          child: Padding(
            padding: tok.pad('snug'),
            child: Row(
              children: [
                Icon(
                  isDone ? Icons.check_circle : Icons.radio_button_unchecked,
                  color: isDone ? tok.accentInk : tok.textFaint,
                  size: 22,
                ),
                SizedBox(width: tok.space('snug')),
                Expanded(
                  child: Text(
                    label,
                    style: tok
                        .bodyStyle(
                          'md',
                          color: isDone ? tok.textMuted : tok.text,
                        )
                        .copyWith(
                          decoration: isDone
                              ? TextDecoration.lineThrough
                              : null,
                        ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: out,
    );
  }

  // ==========================================================================
  // TIMER — three modes, split on which tier owns the FACT:
  //
  //   1. Self-contained (no props): a kitchen timer. Start/Pause/Reset live in
  //      the widget; the whole thing is ephemeral (per-client) because nothing
  //      in the AST reads it.
  //   2. "duration" (seconds): same, but counts DOWN and flags done.
  //   3. "since" (a binding to a start timestamp — ISO-8601 or epoch ms):
  //      a STATE-DRIVEN stopwatch. The durable fact is the timestamp the app's
  //      own actions wrote ($local.walk_start = $now); the TICKING is pure
  //      presentation, recomputed client-side each second from that fact —
  //      exactly the renderer-owned tier, zero dispatches, zero sync. No
  //      Start/Pause/Reset chrome in this mode: the app's actions are the
  //      controls, so painting our own would fork control of one fact.
  //      With "duration" too it counts DOWN from the stamped start ("quiz
  //      closes 10 min after you begin"). An empty/unset "since" renders a
  //      muted idle 00:00 (stable layout while the gate shows/hides around
  //      it). "label" captions the face. Durable elapsed ("how long WAS the
  //      walk") is not this component's job — that's the date_diff ACTION at
  //      end time.
  // ==========================================================================
  Widget _timer(BuildContext context) {
    if (node['since'] != null) return _timerSince(context);
    final tok = t(context);
    final durationSecs = _optInt(node['duration']);
    final running = ephemeral.get<bool>('$path#run', false);
    final accMs = ephemeral.get<int>('$path#acc', 0);
    final startMs = ephemeral.get<int>('$path#start', 0);

    int elapsed() => running
        ? accMs + (DateTime.now().millisecondsSinceEpoch - startMs)
        : accMs;

    Widget face() {
      final el = elapsed();
      int showMs;
      var done = false;
      if (durationSecs != null) {
        final rem = durationSecs * 1000 - el;
        showMs = rem > 0 ? rem : 0;
        done = rem <= 0;
      } else {
        showMs = el;
      }
      final secs = showMs ~/ 1000;
      final mm = (secs ~/ 60).toString().padLeft(2, '0');
      final ss = (secs % 60).toString().padLeft(2, '0');
      return Column(
        children: [
          Text(
            '$mm:$ss',
            style: tok.headingStyle(
              'display2',
              color: done
                  ? tok.toneInk('danger')
                  : (_hasOwnAccent ? tok.accentInk : tok.textStrong),
            ),
          ),
          if (done)
            Text(
              "Time's up!",
              style: tok.bodyStyle(
                'sm',
                weight: 'bold',
                color: tok.toneInk('danger'),
              ),
            ),
          SizedBox(height: tok.space('snug')),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: () {
                  if (running) {
                    ephemeral.set('$path#acc', elapsed());
                    ephemeral.set('$path#run', false);
                  } else {
                    ephemeral.set(
                      '$path#start',
                      DateTime.now().millisecondsSinceEpoch,
                    );
                    ephemeral.set('$path#run', true);
                  }
                },
                icon: Icon(running ? Icons.pause : Icons.play_arrow),
                label: Text(running ? 'Pause' : 'Start'),
                style: FilledButton.styleFrom(backgroundColor: tok.accent),
              ),
              SizedBox(width: tok.space('snug')),
              OutlinedButton.icon(
                onPressed: () {
                  ephemeral.set('$path#run', false);
                  ephemeral.set('$path#acc', 0);
                  ephemeral.set('$path#start', 0);
                },
                icon: const Icon(Icons.refresh),
                label: const Text('Reset'),
              ),
            ],
          ),
        ],
      );
    }

    if (running) {
      return StreamBuilder(
        stream: Stream.periodic(const Duration(seconds: 1)),
        builder: (_, __) => face(),
      );
    }
    return face();
  }

  // Timer mode 3 — see the TIMER header above. The fact (start timestamp) is
  // app state; the tick is renderer-owned presentation derived from it.
  Widget _timerSince(BuildContext context) {
    final tok = t(context);
    final durationSecs = _optInt(node['duration']);
    final label = StateResolver.resolveString(node['label'], state);
    final raw = StateResolver.resolve(node['since'], state);

    DateTime? start;
    if (raw is num && raw > 0) {
      start = DateTime.fromMillisecondsSinceEpoch(raw.toInt());
    } else if (raw is String && raw.isNotEmpty) {
      start = DateTime.tryParse(raw);
    }

    String clock(int totalSecs) {
      final s = totalSecs < 0 ? 0 : totalSecs;
      final hh = s ~/ 3600;
      final mm = ((s % 3600) ~/ 60).toString().padLeft(2, '0');
      final ss = (s % 60).toString().padLeft(2, '0');
      // H:MM:SS past the hour (a long dog walk should not read "75:32"),
      // MM:SS under it (a stopwatch that opens "0:00:14" reads broken).
      return hh > 0 ? '$hh:$mm:$ss' : '$mm:$ss';
    }

    Widget face() {
      // Local re-bind so null-promotion survives the closure boundary.
      final st = start;
      final idle = st == null;
      // Elapsed against the SERVER clock (skew-corrected), because `since`
      // is a server-stamped instant and any recorded duration (date_diff)
      // is server-computed too. Raw DateTime.now() here made the ticking
      // display disagree with the saved history by exactly the device's
      // clock skew.
      final elapsedSecs =
          idle ? 0 : Formatters.serverNow().difference(st).inSeconds;
      int showSecs;
      var done = false;
      if (durationSecs != null && !idle) {
        final rem = durationSecs - elapsedSecs;
        showSecs = rem > 0 ? rem : 0;
        done = rem <= 0;
      } else {
        showSecs = elapsedSecs;
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            clock(showSecs),
            // statValueStyle, not the raw display face: digits stay crisp and
            // TABULAR under decorative fonts, so the face doesn't shudder as
            // digits change width each second.
            style: tok.statValueStyle(
              color: idle
                  ? tok.textFaint
                  : done
                      ? tok.toneInk('danger')
                      : (_hasOwnAccent ? tok.accentInk : tok.textStrong),
            ),
          ),
          if (done)
            Text(
              "Time's up!",
              style: tok.bodyStyle(
                'sm',
                weight: 'bold',
                color: tok.toneInk('danger'),
              ),
            ),
          if (label.isNotEmpty) ...[
            SizedBox(height: tok.space('xtight')),
            Text(
              label,
              style: tok.bodyStyle('sm', color: tok.textMuted),
            ),
          ],
        ],
      );
    }

    // Tick only while there is something to tick: idle and expired-countdown
    // faces are static, so rebuilding them every second is wasted frames.
    final st = start;
    final ticking = st != null &&
        (durationSecs == null ||
            DateTime.now().difference(st).inSeconds < durationSecs);
    if (ticking) {
      return StreamBuilder(
        stream: Stream.periodic(const Duration(seconds: 1)),
        builder: (_, __) => face(),
      );
    }
    return face();
  }

  // ==========================================================================
  // INTERVAL TIMER — work / rest / rounds (HIIT, tabata, pomodoro, drills,
  // steeping tea, meditation bells). Ephemeral tick like Timer (per-client, not
  // synced — a countdown is pure view state). Config: work, rest (secs), rounds.
  // Shows the current PHASE, round X of N, a big MM:SS for the phase, and a ring.
  // Fires "action_id" ONCE when all rounds finish (e.g. celebrate / log the set).
  // Fully theme-token driven; "work_tone"/"rest_tone" recolor the phases.
  // ==========================================================================
  Widget _intervalTimer(BuildContext context) {
    final tok = t(context);
    final work = (_optInt(node['work']) ?? 30).clamp(1, 86400);
    final rest = (_optInt(node['rest']) ?? 15).clamp(0, 86400);
    final rounds = (_optInt(node['rounds']) ?? 3).clamp(1, 999);
    final cycle = work + rest;
    final total = rounds * cycle;
    final workTone = node['work_tone'] as String? ?? 'accent';
    final restTone = node['rest_tone'] as String? ?? 'info';
    final actionId = node['action_id'] as String?;

    final running = ephemeral.get<bool>('$path#irun', false);
    final accMs = ephemeral.get<int>('$path#iacc', 0);
    final startMs = ephemeral.get<int>('$path#istart', 0);
    int elapsedMs() => running
        ? accMs + (DateTime.now().millisecondsSinceEpoch - startMs)
        : accMs;

    Widget face() {
      final e = (elapsedMs() ~/ 1000).clamp(0, total);
      final done = e >= total;

      if (done && running) {
        // Stop the tick and fire the completion action once, after this frame
        // (never dispatch during build).
        WidgetsBinding.instance.addPostFrameCallback((_) {
          ephemeral.set('$path#irun', false);
          ephemeral.set('$path#iacc', total * 1000);
          if (!ephemeral.get<bool>('$path#idone', false)) {
            ephemeral.set('$path#idone', true);
            if (actionId != null && actionId.isNotEmpty) {
              onAction?.call(
                actionId,
                StateResolver.resolve(node['action_payload'], state),
              );
            }
          }
        });
      }

      final round = done ? rounds : (e ~/ cycle) + 1;
      final within = e % cycle;
      final inWork = within < work;
      final phaseTone = done ? 'success' : (inWork ? workTone : restTone);
      final phaseLabel = done
          ? (StateResolver.resolveString(node['done_label'], state).isNotEmpty
                ? StateResolver.resolveString(node['done_label'], state)
                : 'Done')
          : (inWork ? 'WORK' : 'REST');
      final phaseLen = inWork ? work : rest;
      final remain = done ? 0 : (inWork ? work - within : cycle - within);
      final pct = done
          ? 1.0
          : (phaseLen == 0 ? 0.0 : (phaseLen - remain) / phaseLen);
      final mm = (remain ~/ 60).toString().padLeft(2, '0');
      final ss = (remain % 60).toString().padLeft(2, '0');
      final ringColor = tok.toneColor(phaseTone);

      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            done ? phaseLabel : '$phaseLabel · ROUND $round/$rounds',
            style: tok.bodyStyle('sm', weight: 'bold', color: ringColor),
          ),
          SizedBox(height: tok.space('snug')),
          SizedBox(
            width: 180,
            height: 180,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 180,
                  height: 180,
                  child: CircularProgressIndicator(
                    value: pct.clamp(0.0, 1.0),
                    strokeWidth: 12,
                    backgroundColor: tok.surfaceInset,
                    valueColor: AlwaysStoppedAnimation(ringColor),
                  ),
                ),
                Text(
                  done ? '00:00' : '$mm:$ss',
                  style: tok.headingStyle('display2', color: tok.textStrong),
                ),
              ],
            ),
          ),
          SizedBox(height: tok.space('snug')),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: () {
                  if (running) {
                    ephemeral.set('$path#iacc', elapsedMs());
                    ephemeral.set('$path#irun', false);
                  } else {
                    // Restart from a finished state clears the done latch.
                    if (ephemeral.get<bool>('$path#idone', false)) {
                      ephemeral.set('$path#idone', false);
                      ephemeral.set('$path#iacc', 0);
                    }
                    ephemeral.set(
                      '$path#istart',
                      DateTime.now().millisecondsSinceEpoch,
                    );
                    ephemeral.set('$path#irun', true);
                  }
                },
                icon: Icon(running ? Icons.pause : Icons.play_arrow),
                label: Text(running ? 'Pause' : 'Start'),
                style: FilledButton.styleFrom(backgroundColor: tok.accent),
              ),
              SizedBox(width: tok.space('snug')),
              OutlinedButton.icon(
                onPressed: () {
                  ephemeral.set('$path#irun', false);
                  ephemeral.set('$path#iacc', 0);
                  ephemeral.set('$path#istart', 0);
                  ephemeral.set('$path#idone', false);
                },
                icon: const Icon(Icons.refresh),
                label: const Text('Reset'),
              ),
            ],
          ),
        ],
      );
    }

    if (running) {
      return StreamBuilder(
        stream: Stream.periodic(const Duration(milliseconds: 250)),
        builder: (_, __) => face(),
      );
    }
    return face();
  }

  // ==========================================================================
  // HERO CARD — a media cover card: background image + legibility scrim +
  // overlaid badge / title / subtitle / CTA (and/or arbitrary children). The
  // "feels designed" card that headlines a feed or sits inside a Carousel
  // (Today's Workout, Featured Program, a recipe hero, a course, an event).
  // Tapping fires "action_id". Works with NO image too (falls back to a tinted
  // surface with dark text). Everything is token-driven and optional, so one
  // app's hero can look nothing like another's.
  // ==========================================================================
  Widget _heroCard(BuildContext context) {
    final tok = t(context);
    final img = StateResolver.resolveString(
      node['image'] ?? node['background_image'],
      state,
    );
    final hasImg = img.isNotEmpty && !_RenderNode._isSvgUrl(img);
    final title = StateResolver.resolveString(node['title'], state);
    final subtitle = StateResolver.resolveString(node['subtitle'], state);
    final badge = StateResolver.resolveString(
      node['badge'] ?? node['eyebrow'],
      state,
    );
    final cta = StateResolver.resolveString(node['cta'], state);
    final height = _optDouble(node['height']) ?? 200;
    final scrim = ((_optDouble(node['scrim']) ?? 0.55).clamp(
      0.0,
      0.95,
    )).toDouble();
    final tone = node['tone'] as String? ?? 'accent';
    final center = node['align'] == 'center';

    // On a photo, text is white on a dark scrim; with no photo, dark text on
    // the tinted surface stays readable.
    final fg = hasImg ? Colors.white : tok.textStrong;
    final fgMuted = hasImg ? Colors.white.withOpacity(0.86) : tok.textMuted;

    final overlay = <Widget>[];
    if (badge.isNotEmpty) {
      overlay.add(
        Container(
          padding: EdgeInsets.symmetric(
            horizontal: tok.space('tight'),
            vertical: tok.space('xtight'),
          ),
          decoration: BoxDecoration(
            color: tok.toneColor(tone),
            borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
          ),
          child: Text(
            badge.toUpperCase(),
            style: tok.bodyStyle(
              'xs',
              weight: 'bold',
              color: tok.toneText(tone),
            ),
          ),
        ),
      );
      overlay.add(SizedBox(height: tok.space('snug')));
    }
    if (title.isNotEmpty) {
      overlay.add(
        _partTitle(context, 'title', title, tok.headingStyle('h2', color: fg)) ??
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: tok.headingStyle('h2', color: fg),
            ),
      );
    }
    if (subtitle.isNotEmpty) {
      overlay.add(SizedBox(height: tok.space('xtight')));
      overlay.add(
        _partTitle(context, 'subtitle', subtitle, tok.bodyStyle('sm', color: fgMuted)) ??
            Text(
              subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: tok.bodyStyle('sm', color: fgMuted),
            ),
      );
    }
    final custom = _children(context);
    if (custom.isNotEmpty) {
      overlay.add(SizedBox(height: tok.space('snug')));
      overlay.addAll(custom);
    }
    if (cta.isNotEmpty) {
      overlay.add(SizedBox(height: tok.space('normal')));
      overlay.add(
        Container(
          padding: EdgeInsets.symmetric(
            horizontal: tok.space('normal'),
            vertical: tok.space('tight'),
          ),
          decoration: BoxDecoration(
            color: tok.toneColor(tone),
            borderRadius: BorderRadius.circular(tok.radiusFor('control')),
          ),
          child: Text(
            cta,
            style: tok.bodyStyle(
              'sm',
              weight: 'bold',
              color: tok.toneText(tone),
            ),
          ),
        ),
      );
    }

    final card = ClipRRect(
      borderRadius: tok.brFor('card'),
      child: Container(
        height: height,
        decoration: BoxDecoration(
          color: hasImg ? tok.surfaceInset : tok.accentBand,
          image: hasImg
              ? DecorationImage(
                  image: CachedNetworkImageProvider(img),
                  fit: BoxFit.cover,
                )
              : null,
        ),
        child: Container(
          decoration: hasImg
              ? BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: center
                        ? [
                            Colors.black.withOpacity(scrim * 0.8),
                            Colors.black.withOpacity(scrim * 0.8),
                          ]
                        : [
                            Colors.black.withOpacity(scrim * 0.15),
                            Colors.black.withOpacity(scrim),
                          ],
                  ),
                )
              : null,
          padding: tok.pad('relaxed'),
          child: Column(
            mainAxisAlignment: center
                ? MainAxisAlignment.center
                : MainAxisAlignment.end,
            crossAxisAlignment: center
                ? CrossAxisAlignment.center
                : CrossAxisAlignment.start,
            children: overlay,
          ),
        ),
      ),
    );

    final actionId = node['action_id'] as String?;
    if (actionId == null || actionId.isEmpty) return card;
    return _Pressable(
      ephemeral: ephemeral,
      pathKey: '$path#hero',
      onTap: () => onAction?.call(
        actionId,
        StateResolver.resolve(node['action_payload'], state),
      ),
      builder: (_, __) => card,
    );
  }

  // ==========================================================================
  // DAY STRIP — a horizontally scrolling row of selectable day/date cells, each
  // with an optional progress mark. The compact date navigator of trackers,
  // habit apps, journals, booking flows. "days":[{label,sublabel?,value?,
  // progress?,tone?}]. Selecting a cell writes its value to "bind" ($local) and
  // fires "action_id" (so it can drive a filter/fetch), exactly like an input.
  // Progress is 0..1 (a ring/bar under the number). Nothing here is synced —
  // "which day am I viewing" is per-client $local, not shared data.
  // ==========================================================================
  Widget _dayStrip(BuildContext context) {
    final tok = t(context);
    final days = StateResolver.resolveList(
      node['days'],
      state,
    ).whereType<Map>().toList();
    if (days.isEmpty) return const SizedBox.shrink();
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final selected = bind.isNotEmpty
        ? StateResolver.resolveBindString(bind, state)
        : '';

    String valOf(Map d) => (d['value'] ?? d['label'] ?? '').toString();

    Widget cell(Map d) {
      final label = StateResolver.resolveString(d['label'], state);
      final sub = StateResolver.resolveString(d['sublabel'], state);
      final v = valOf(d);
      final active = bind.isNotEmpty && v.isNotEmpty && v == selected;
      final prog = _optDouble(d['progress']);
      final tone = d['tone'] as String? ?? 'accent';
      return _Pressable(
        ephemeral: ephemeral,
        pathKey: '$path#day#$v',
        onTap: bind.isEmpty ? null : () => _emitInput(normalized, v),
        builder: (_, __) => Container(
          width: 58,
          margin: EdgeInsets.only(right: tok.space('tight')),
          padding: EdgeInsets.symmetric(vertical: tok.space('snug')),
          decoration: BoxDecoration(
            color: active ? tok.accentSoft : tok.surfaceInset,
            borderRadius: tok.brFor('card'),
            border: active
                ? Border.all(color: tok.accent, width: 1.5)
                : Border.all(color: Colors.transparent, width: 1.5),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (sub.isNotEmpty)
                Text(
                  sub.toUpperCase(),
                  style: tok.bodyStyle(
                    'xs',
                    color: active ? tok.toneText('accent') : tok.textMuted,
                    weight: active ? 'bold' : null,
                  ),
                ),
              SizedBox(height: tok.space('xtight')),
              Text(
                label,
                style: tok.headingStyle(
                  'h4',
                  color: active ? tok.toneText('accent') : tok.text,
                ),
              ),
              if (prog != null) ...[
                SizedBox(height: tok.space('tight')),
                SizedBox(
                  width: 26,
                  height: 4,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: prog.clamp(0.0, 1.0),
                      backgroundColor: tok.hairline,
                      valueColor: AlwaysStoppedAnimation(tok.toneColor(tone)),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return SizedBox(
      height: 88,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.zero,
        children: [for (final d in days) cell(d)],
      ),
    );
  }

  // ==========================================================================
  // ACTIVITY RINGS — concentric progress rings (the fitness "close your rings"
  // motif, but general: goals, budget vs spent, capacity, quotas, poll splits).
  // "rings":[{value,max?,tone?,label?}] outer→inner. Center shows optional
  // "center_value"/"center_label". Pure presentation over bound numbers.
  // ==========================================================================
  Widget _activityRings(BuildContext context) {
    final tok = t(context);
    final rings = StateResolver.resolveList(
      node['rings'],
      state,
    ).whereType<Map>().toList();
    if (rings.isEmpty) return const SizedBox.shrink();
    final size = _optDouble(node['size']) ?? 160;
    final stroke = _optDouble(node['stroke']) ?? 12;
    final gap = _optDouble(node['gap']) ?? 4;
    final centerValue = StateResolver.resolveString(
      node['center_value'],
      state,
    );
    final centerLabel = StateResolver.resolveString(
      node['center_label'],
      state,
    );
    // Optional avatar/photo in the hollow center — the gamified "member ring"
    // (points toward a target, a person's progress). Accepts a url or an emoji.
    final centerImage = StateResolver.resolveString(
      node['center_image'],
      state,
    );

    final layers = <Widget>[];
    for (var i = 0; i < rings.length; i++) {
      final r = rings[i];
      final value = _numProp(r['value'], 0);
      final max = _numProp(r['max'], 100);
      final pct = max == 0 ? 0.0 : (value / max).clamp(0.0, 1.0);
      final tone = r['tone'] as String? ?? 'accent';
      final dim = size - i * (stroke * 2 + gap);
      if (dim <= 0) break;
      layers.add(
        SizedBox(
          width: dim,
          height: dim,
          child: CircularProgressIndicator(
            value: pct,
            strokeWidth: stroke,
            backgroundColor: tok.surfaceInset,
            valueColor: AlwaysStoppedAnimation(tok.toneColor(tone)),
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: size,
          height: size,
          child: Stack(
            alignment: Alignment.center,
            children: [
              ...layers,
              if (centerImage.isNotEmpty)
                _avatarCircle(context, centerImage, size: size * 0.42)
              else if (centerValue.isNotEmpty || centerLabel.isNotEmpty)
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (centerValue.isNotEmpty)
                      Text(
                        centerValue,
                        style: tok.headingStyle('h3', color: tok.textStrong),
                      ),
                    if (centerLabel.isNotEmpty)
                      Text(
                        centerLabel,
                        style: tok.bodyStyle('xs', color: tok.textMuted),
                      ),
                  ],
                ),
            ],
          ),
        ),
        // With a center avatar, the value/label read BELOW the rings so they
        // don't collide with the photo.
        if (centerImage.isNotEmpty &&
            (centerValue.isNotEmpty || centerLabel.isNotEmpty)) ...[
          SizedBox(height: tok.space('tight')),
          if (centerValue.isNotEmpty)
            Text(
              centerValue,
              style: tok.headingStyle('h4', color: tok.textStrong),
            ),
          if (centerLabel.isNotEmpty)
            Text(centerLabel, style: tok.bodyStyle('xs', color: tok.textMuted)),
        ],
      ],
    );
  }

  // ==========================================================================
  // COUNTER RING — a big, tappable radial counter (reps, servings, glasses of
  // water, tally, attendees). Tap the ring to add "step"; long-press or the −
  // button to subtract; bounded by min/max. Writes to "bind" ($local) when
  // given, else fires "action_id" with the new value (so it can drive a $state
  // increment). "value" reads the current number (or bind). "max" turns the ring
  // into a progress toward a goal; without it the ring stays full.
  // ==========================================================================
  Widget _counterRing(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String? ?? '';
    final normalized = StateResolver.normalizeBind(bind);
    final actionId = node['action_id'] as String?;
    final min = _optDouble(node['min']);
    final max = _optDouble(node['max']);
    final step = _optDouble(node['step']) ?? 1;
    final size = _optDouble(node['size']) ?? 150;
    final tone = node['tone'] as String? ?? 'accent';
    final unit = StateResolver.resolveString(node['unit'], state);
    final label = StateResolver.resolveString(node['label'], state);

    double current;
    if (bind.isNotEmpty) {
      final r = StateResolver.resolveBind(bind, state);
      current = r is num ? r.toDouble() : (min ?? 0);
    } else {
      current = _numProp(node['value'], min ?? 0);
    }

    void emit(double next) {
      var v = next;
      if (min != null && v < min) v = min;
      if (max != null && v > max) v = max;
      final out = v == v.roundToDouble() ? v.toInt() : v;
      if (bind.isNotEmpty) {
        _emitInput(normalized, out);
      } else if (actionId != null && actionId.isNotEmpty) {
        onAction?.call(actionId, {'value': out});
      }
    }

    final pct = (max != null && max != (min ?? 0))
        ? ((current - (min ?? 0)) / (max - (min ?? 0))).clamp(0.0, 1.0)
        : 1.0;
    final shown = current == current.roundToDouble()
        ? current.toInt().toString()
        : current.toStringAsFixed(1);

    final ring = GestureDetector(
      onTap: () => emit(current + step),
      onLongPress: () => emit(current - step),
      child: SizedBox(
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
                strokeWidth: 14,
                backgroundColor: tok.surfaceInset,
                valueColor: AlwaysStoppedAnimation(tok.toneColor(tone)),
              ),
            ),
            // RENDER-PLAN part 2: a fixed ring and a number that grows with the
            // text — at iOS's 3.1x the two lines were 71px taller than the
            // ring. They scale down to sit inside the stroke.
            Padding(
              padding: const EdgeInsets.all(18),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      shown,
                      style: tok.headingStyle('display2', color: tok.textStrong),
                    ),
                    if (unit.isNotEmpty)
                      Text(unit, style: tok.bodyStyle('sm', color: tok.textMuted)),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );

    Widget roundBtn(IconData icon, VoidCallback onTap) => InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        padding: EdgeInsets.all(tok.space('tight')),
        decoration: BoxDecoration(
          color: tok.surfaceInset,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 22, color: tok.toneInk(tone)),
      ),
    );

    final showButtons = node['buttons'] != false;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // RENDER-PLAN: ring plus two buttons outgrew a small phone's column.
        // The group scales down as one, so − and + stay beside their ring.
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (showButtons) ...[
                roundBtn(Icons.remove, () => emit(current - step)),
                SizedBox(width: tok.space('normal')),
              ],
              ring,
              if (showButtons) ...[
                SizedBox(width: tok.space('normal')),
                roundBtn(Icons.add, () => emit(current + step)),
              ],
            ],
          ),
        ),
        if (label.isNotEmpty) ...[
          SizedBox(height: tok.space('tight')),
          Text(label, style: tok.bodyStyle('sm', color: tok.textMuted)),
        ],
      ],
    );
  }

  // ==========================================================================
  // STICKY BAR & FAB — pinned chrome (see [AstChrome]). These builders draw the
  // CONTENT; positioning is owned by the overlay layer. Reached only when
  // `chrome` is true, so a StickyBar/Fab in the scrolling body renders nothing
  // there and appears once, fixed to the viewport, instead.
  // ==========================================================================
  // StickyBar — a bottom action bar that never scrolls away (primary CTA,
  // add-to-cart, "Log Weight", a running total + checkout, a wizard's Next).
  // Its children are laid out in a row; "layout":"row" (default) | "column".
  Widget _stickyBar(BuildContext context) {
    final tok = t(context);
    final column = node['layout'] == 'column';
    final kids = _children(context);
    final inner = column
        ? Column(mainAxisSize: MainAxisSize.min, children: kids)
        : _safeRow(
            kids.map<Widget>((w) => Expanded(child: w)).toList(),
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
          );
    return Material(
      color: Colors.transparent,
      child: Container(
        decoration: BoxDecoration(
          color: tok.surface,
          border: Border(top: BorderSide(color: tok.hairline)),
          boxShadow: tok.elevation(2),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tok.space('normal'),
              vertical: tok.space('snug'),
            ),
            child: inner,
          ),
        ),
      ),
    );
  }

  // Fab — a floating action button, bottom-right by default. "icon" + optional
  // "label" (extended FAB). Fires "action_id". The always-available "+" of a
  // list/log app (add task, new entry, compose).
  // Zero-plumbing modal triggers, shared by every tappable launcher (Button,
  // ListRow action, Tile, Fab, Menu item, tappable Card…): a node or inline
  // action-spec carrying "opens_modal":"<id>" / "closes_modal":"<id>" toggles
  // the renderer-owned modal directly — no declared $local bool, no
  // set-true/false action. Centralised so a modal launcher behaves identically
  // wherever it appears instead of silently no-opping on some components.
  bool _hasModalTrigger(Map spec) {
    final o = (spec['opens_modal'] as String?)?.trim();
    final c = (spec['closes_modal'] as String?)?.trim();
    return (o != null && o.isNotEmpty) || (c != null && c.isNotEmpty);
  }

  void _applyModalTriggers(Map spec) {
    final o = (spec['opens_modal'] as String?)?.trim();
    final c = (spec['closes_modal'] as String?)?.trim();
    if (o != null && o.isNotEmpty) ephemeral.set('modal_open#$o', true);
    if (c != null && c.isNotEmpty) ephemeral.set('modal_open#$c', false);
  }

  Widget _fab(BuildContext context) {
    final tok = t(context);
    final icon = node['icon'] as String?;
    final label = StateResolver.resolveString(node['label'], state);
    final tone = node['tone'] as String? ?? 'accent';
    final actionId = node['action_id'] as String?;
    final hasModal = _hasModalTrigger(node);
    void tap() {
      _applyModalTriggers(node);
      if (actionId != null && actionId.isNotEmpty) {
        onAction?.call(
          actionId,
          StateResolver.resolve(node['action_payload'], state),
        );
      }
    }

    final bg = tok.toneColor(tone);
    final fg = tok.onTone(tone);
    final child = label.isNotEmpty
        ? FloatingActionButton.extended(
            onPressed: (actionId == null || actionId.isEmpty) && !hasModal
                ? null
                : tap,
            backgroundColor: bg,
            foregroundColor: fg,
            icon: icon != null ? Icon(_iconData(icon)) : null,
            label: Text(label),
          )
        : FloatingActionButton(
            onPressed: (actionId == null || actionId.isEmpty) && !hasModal
                ? null
                : tap,
            backgroundColor: bg,
            foregroundColor: fg,
            child: Icon(_iconData(icon ?? 'add')),
          );
    return Padding(
      padding: EdgeInsets.only(
        right: tok.space('normal'),
        bottom: tok.space('snug'),
      ),
      child: Align(alignment: Alignment.centerRight, child: child),
    );
  }

  // ==========================================================================
  // AVATAR GROUP — a cluster of member/person avatars. Two modes:
  //  • DISPLAY (default): overlapping bubbles with a "+N" overflow — attendees,
  //    assignees, participants, "who's in" on an event or task.
  //  • SELECTABLE (set "bind"): a scrollable row of tappable avatars that writes
  //    the picked value to $local and fires action_id — the MEMBER FILTER (All ·
  //    person · person …) at the top of a list/calendar. Optional "all_label" /
  //    "all_icon" prepends an "everyone" cell that clears the filter (writes "").
  // avatars: [{src?/image?, label?/name?, value?, tone?}] (or bare url strings).
  // src accepts a photo url OR an emoji/icon glyph, so it fits any app's identity.
  // ==========================================================================
  Widget _avatarGroup(BuildContext context) {
    final tok = t(context);
    final raw = StateResolver.resolveList(node['avatars'], state);
    final items = raw
        .map<Map<String, dynamic>>(
          (e) => e is Map ? Map<String, dynamic>.from(e) : {'src': '$e'},
        )
        .toList();
    final size = _optDouble(node['size']) ?? 40;

    String srcOf(Map m) =>
        StateResolver.resolveString(m['src'] ?? m['image'], state);
    String labelOf(Map m) =>
        StateResolver.resolveString(m['label'] ?? m['name'], state);
    String valueOf(Map m) {
      final v = m['value'] ?? m['label'] ?? m['name'];
      return v == null ? '' : StateResolver.resolveString(v, state);
    }

    String toneOf(Map m) => m['tone'] as String? ?? 'accent';

    final bind = node['bind'] as String? ?? '';

    // SELECTABLE — the member filter.
    if (bind.isNotEmpty) {
      final normalized = StateResolver.normalizeBind(bind);
      final selected = StateResolver.resolveBindString(bind, state);
      final anyLabels =
          node['all_label'] != null || items.any((m) => labelOf(m).isNotEmpty);

      Widget cell(String value, String src, String label, String tone) {
        final active = value == selected;
        return Padding(
          padding: EdgeInsets.only(right: tok.space('snug')),
          child: _Pressable(
            ephemeral: ephemeral,
            pathKey: '$path#am#$value',
            onTap: () => _emitInput(normalized, value),
            builder: (_, __) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: active ? tok.accent : Colors.transparent,
                      width: 2,
                    ),
                  ),
                  child: _avatarCircle(
                    context,
                    src,
                    label: label,
                    size: size,
                    tone: tone,
                  ),
                ),
                if (label.isNotEmpty) ...[
                  SizedBox(height: tok.space('xtight')),
                  SizedBox(
                    width: size + 12,
                    child: Text(
                      label,
                      maxLines: 1,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: tok.bodyStyle(
                        'xs',
                        color: active ? tok.toneText('accent') : tok.textMuted,
                        weight: active ? 'semibold' : null,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      }

      final cells = <Widget>[];
      final allLabel = StateResolver.resolveString(node['all_label'], state);
      if (allLabel.isNotEmpty || node['all_icon'] != null) {
        cells.add(
          cell(
            '',
            node['all_icon']?.toString() ?? 'group',
            allLabel,
            'neutral',
          ),
        );
      }
      for (final m in items) {
        cells.add(cell(valueOf(m), srcOf(m), labelOf(m), toneOf(m)));
      }
      return SizedBox(
        height: anyLabels ? size + 28 : size + 8,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.zero,
          children: cells,
        ),
      );
    }

    // DISPLAY — overlapping stack with "+N".
    if (items.isEmpty) return const SizedBox.shrink();
    final max = _optInt(node['max']) ?? 5;
    final shown = items.take(max).toList();
    final overflow = items.length - shown.length;
    final overlap = node['overlap'] != false;
    final step = overlap ? size * 0.66 : size + tok.space('xtight');

    final stackKids = <Widget>[];
    for (var i = 0; i < shown.length; i++) {
      stackKids.add(
        Positioned(
          left: i * step,
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: tok.surface, width: 2),
            ),
            child: _avatarCircle(
              context,
              srcOf(shown[i]),
              label: labelOf(shown[i]),
              size: size,
              tone: toneOf(shown[i]),
            ),
          ),
        ),
      );
    }
    if (overflow > 0) {
      stackKids.add(
        Positioned(
          left: shown.length * step,
          child: Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: tok.surfaceInset,
              shape: BoxShape.circle,
              border: Border.all(color: tok.surface, width: 2),
            ),
            child: Text(
              '+$overflow',
              style: tok.bodyStyle('xs', weight: 'bold', color: tok.textMuted),
            ),
          ),
        ),
      );
    }
    final count = shown.length + (overflow > 0 ? 1 : 0);
    final width = count == 0 ? 0.0 : (count - 1) * step + size;
    final group = SizedBox(
      width: width,
      height: size,
      child: Stack(children: stackKids),
    );

    final actionId = node['action_id'] as String?;
    if (actionId == null || actionId.isEmpty) return group;
    return _Pressable(
      ephemeral: ephemeral,
      pathKey: '$path#ag',
      onTap: () =>
          onAction?.call(actionId, _resolvePayload(node['action_payload'])),
      builder: (_, __) => group,
    );
  }

  // ==========================================================================
  // TILE — a tappable dashboard tile: a tinted icon + title + subtitle + an
  // optional count badge. The atom of hub / home screens (Lists · Calendar ·
  // Messages · Budget · Gallery …). Tapping NAVIGATES to "screen" (zero-wiring,
  // like NavBar) OR fires "action_id". Drop several in a Grid for a bento home.
  // ==========================================================================
  Widget _tile(BuildContext context) {
    final tok = t(context);
    final icon = node['icon']?.toString() ?? '';
    final title = StateResolver.resolveString(node['title'], state);
    final subtitle = StateResolver.resolveString(node['subtitle'], state);
    final badge = StateResolver.resolveString(node['badge'], state);
    final tone = _resolveTone(node, fallback: 'accent');
    final screen = node['screen']?.toString();
    final actionId = node['action_id'] as String?;

    void tap() {
      _applyModalTriggers(node);
      if (screen != null && screen.isNotEmpty) {
        onAction?.call('__input_update__', {
          'bind': '__screen__',
          'value': screen,
        });
      } else if (actionId != null && actionId.isNotEmpty) {
        onAction?.call(actionId, _resolvePayload(node['action_payload']));
      }
    }

    final iconTile = icon.isEmpty
        ? const SizedBox.shrink()
        : Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: tok.toneSoft(tone),
              borderRadius: tok.brFor('control'),
            ),
            child: _glyph(icon, size: 22, color: tok.toneInk(tone)),
          );

    final card = Container(
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.surface,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.hairline),
        boxShadow: tok.elevation(1),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _partTitle(context, 'title', title, tok.bodyStyle('md', weight: 'semibold')) ??
                    Text(
                      title,
                      style: tok.bodyStyle('md', weight: 'semibold'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                if (subtitle.isNotEmpty) ...[
                  SizedBox(height: tok.space('xtight')),
                  _partTitle(context, 'subtitle', subtitle, tok.bodyStyle('sm', color: tok.textMuted)) ??
                      Text(
                        subtitle,
                        style: tok.bodyStyle('sm', color: tok.textMuted),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                ],
              ],
            ),
          ),
          SizedBox(width: tok.space('snug')),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              iconTile,
              if (badge.isNotEmpty) ...[
                SizedBox(height: tok.space('tight')),
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: tok.space('tight'),
                    vertical: tok.space('xtight') * 0.6,
                  ),
                  decoration: BoxDecoration(
                    color: tok.toneColor(tone),
                    borderRadius: BorderRadius.circular(tok.radiusFor('pill')),
                  ),
                  child: Text(
                    badge,
                    style: tok.bodyStyle(
                      'xs',
                      weight: 'bold',
                      color: tok.toneText(tone),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );

    if ((screen == null || screen.isEmpty) &&
        (actionId == null || actionId.isEmpty) &&
        !_hasModalTrigger(node)) {
      return card;
    }
    return _Pressable(
      ephemeral: ephemeral,
      pathKey: '$path#tile',
      onTap: tap,
      builder: (_, __) => card,
    );
  }
}
