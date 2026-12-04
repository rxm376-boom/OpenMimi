part of '../ast_renderer.dart';

// MediaCard, showcase components, photo approval, leave-behind, Q&A box, collage.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

extension _MediaProfileBuilders on _RenderNode {

  // ==========================================================================
  // AUDIO PLAYER — plays a hosted audio URL bound from state. Used inside a List
  // iterator to play back a feed of stored voice clips (binds $clip.url), like
  // Image renders a stored image URL. Read-only, with a built-in Report action
  // (fires the reserved __report_audio__ so the host flags it — moderation is a
  // platform capability, not something each app has to wire).
  // ==========================================================================
  // ==========================================================================
  // MEDIACARD — the song / video slot.
  //
  // The owner pastes a Spotify, Apple Music, YouTube, SoundCloud or Vimeo link
  // (or types a song name) and the SERVER resolves it into a canonical ref:
  // {provider, kind, url, embed_url, preview_url, title, subtitle, artwork,
  // duration_ms}. Nothing here sniffs a URL — by the time a ref reaches this
  // widget, every decision about what it is has already been made.
  //
  // TWO PRESENTATIONS, and the split is a platform fact, not a preference:
  //   • web, with an embed_url → the PROVIDER's own iframe. A Spotify embed
  //     plays the full track for a signed-in Premium viewer; YouTube plays the
  //     real video. Nothing we could build beats that.
  //   • native (or no embed_url) → OUR card. In an app WebView nobody is
  //     signed into Spotify, so its iframe is a login wall wearing a player's
  //     clothes. We show artwork + title + artist, play the 30s preview
  //     (sourced from Apple, which still serves one — Spotify's preview_url
  //     has been null for new apps since Nov 2024), and hand off to the
  //     Spotify app the person actually has installed.
  //
  // "source":"now_playing" reads $context.now_playing instead of a bind: a
  // server-assembled, read-only view of the OWNER's live Spotify. There is no
  // state key and nothing for the owner to fill in.
  Widget _mediaCard(BuildContext context) {
    final tok = t(context);

    final source = StateResolver.resolveString(node['source'], state);
    final isNowPlaying = source == 'now_playing';

    final bindRaw = node['bind'] as String?;
    final hasBind =
        !isNowPlaying && bindRaw != null && bindRaw.isNotEmpty;
    final (readPath, writeKey) =
        hasBind ? _RenderNode._videoBindPaths(bindRaw!) : ('', '');

    final raw = isNowPlaying
        ? StateResolver.resolve(r'$context.now_playing', state)
        : (hasBind ? StateResolver.resolve(readPath, state) : null);

    final ref = _RenderNode._mediaRef(raw);
    final hasMedia = ref['url']!.isNotEmpty ||
        ref['embed_url']!.isNotEmpty ||
        ref['title']!.isNotEmpty;

    final placeholder = StateResolver.resolveString(node['placeholder'], state);
    final label = StateResolver.resolveString(node['title'], state);
    final kind = StateResolver.resolveString(node['kind'], state);
    final variant = StateResolver.resolveString(node['variant'], state);

    final isOwner = _hostViewer(state);
    // Curating a song slot is ORDINARY page use, not build tooling — same
    // posture as Currently / PhotoGallery / VideoEmbed. Add AND replace work
    // in normal view mode; the server owner-gates the write regardless.
    final canEdit = hasBind && isOwner && onAction != null;
    final editKey = '$path#mediaedit';
    final editing = ephemeral.get(editKey, false);

    if ((canEdit && !hasMedia) || (canEdit && editing)) {
      return _MediaLinkAddView(
        tok: tok,
        kind: kind.isEmpty ? 'music' : kind,
        label: label.isNotEmpty
            ? label
            : (hasMedia ? 'Replace' : (kind == 'video' ? 'Add a video' : 'Add a song')),
        // Fire-and-forget, like __currently_add__: onAction returns void, and
        // the resolved ref arrives back through normal state sync, which
        // replaces this widget. A failure surfaces as the host's snackbar and
        // the add view stays put, so the person can try another link.
        onResolve: (input) {
          onAction?.call('__media_link_resolve__', {
            'key': writeKey,
            'input': input,
            'hint': kind == 'video' ? 'video' : 'music',
          });
          if (hasMedia) ephemeral.set(editKey, false);
        },
        onExit: hasMedia ? () => ephemeral.set(editKey, false) : null,
      );
    }

    if (!hasMedia) {
      // now_playing with nothing playing, or a slot a visitor is looking at.
      if (placeholder.isEmpty) return const SizedBox.shrink();
      return _mediaEmptySlot(tok, placeholder, kind);
    }

    // CLICK-TO-PLAY, and the reason is pointer events, not taste.
    //
    // A provider embed on web is a real DOM <iframe> composited into the page.
    // The browser routes pointer events to it directly, so Flutter widgets
    // painted "above" it — the owner's edit pencil, and in the worst case the
    // host's own edit/publish chrome — stop receiving taps: the click lands in
    // the iframe and YouTube opens its video instead. Painting order does not
    // win an argument with the DOM.
    //
    // So the iframe only ever mounts after a deliberate tap on the poster, and
    // NEVER while edit mode is open (arranging a page is not watching it). A
    // page therefore has zero live iframes until someone asks for one, which
    // also means a profile with several of these stops loading several video
    // players on open.
    final inEditMode = EditScope.of(context);
    final playKey = '$path#mediaplay';
    final activated = ephemeral.get(playKey, false) && !inEditMode;

    final card = _MediaCardView(
      tok: tok,
      ref: ref,
      variant: variant,
      live: isNowPlaying,
      activated: activated,
      // In edit mode the poster is inert: no activation, so the pencil and the
      // publish bar are always reachable.
      onActivate: inEditMode ? null : () => ephemeral.set(playKey, true),
      onOpen: () {
        final u = ref['url']!;
        if (u.isNotEmpty) openExternalUrl(u);
      },
    );

    if (!canEdit) return card;

    final changeLabel = kind == 'video' ? 'Change video' : 'Change song';

    // Once a player IS live, an overlaid control would sit over the iframe and
    // be just as dead as before — so the owner's control moves BELOW it.
    if (activated) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          card,
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () {
                ephemeral.set(playKey, false);
                ephemeral.set(editKey, true);
              },
              icon: const Icon(Icons.edit, size: 14),
              label: Text(changeLabel, style: tok.bodyStyle('sm')),
            ),
          ),
        ],
      );
    }

    return Stack(
      children: [
        card,
        Positioned(
          top: 4,
          right: 4,
          child: Material(
            color: Colors.black38,
            shape: const CircleBorder(),
            child: IconButton(
              icon: const Icon(Icons.edit, size: 16, color: Colors.white),
              tooltip: changeLabel,
              onPressed: () => ephemeral.set(editKey, true),
            ),
          ),
        ),
      ],
    );
  }

  Widget _mediaEmptySlot(DesignTokens tok, String placeholder, String kind) {
    return Container(
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('card'),
      ),
      child: Row(
        children: [
          Icon(
            kind == 'video' ? Icons.play_circle_outline : Icons.music_note,
            size: 24,
            color: tok.textMuted,
          ),
          SizedBox(width: tok.space('snug')),
          Expanded(
            child: Text(
              placeholder,
              style: tok.bodyStyle('sm', color: tok.textMuted),
            ),
          ),
        ],
      ),
    );
  }

  // AudioPlayer: plays a hosted clip. With "bind" it becomes OWNER-FILLABLE
  // (mirrors VideoEmbed): while the bound $state key is empty the owner (in
  // edit mode) sees an add flow — upload a file or paste a direct audio link —
  // and everyone else sees the designed placeholder. The canonical "profile
  // song" slot. The uploaded URL is durable shared content, so the bind
  // normalizes to $state and the write goes through the gated owner path.
  Widget _audioPlayer(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String?;
    final hasBind = bind != null && bind.isNotEmpty;
    final (readPath, writeKey) = hasBind ? _RenderNode._videoBindPaths(bind!) : ('', '');
    final url = hasBind
        ? StateResolver.resolveString(readPath, state)
        : StateResolver.resolveString(node['src'] ?? node['url'], state);
    final title = StateResolver.resolveString(
      node['title'] ?? node['label'],
      state,
    );
    final durationLabel = StateResolver.resolveString(node['duration'], state);
    final placeholder = StateResolver.resolveString(node['placeholder'], state);

    final isOwner = _hostViewer(state);
    // Owner curation of a bound audio slot is ORDINARY app use (a "song of
    // the moment" gets swapped routinely), not build tooling — so add AND
    // replace both work in normal view mode, like Currently and PhotoGallery.
    // Replace is still two deliberate steps (pencil → pick a file, with a
    // cancel), so a casual tap can't nuke a set song. The write path is
    // __owner_field_update__, owner-gated server-side regardless.
    final canEdit = hasBind && isOwner && onAction != null;
    final canAdd = canEdit;
    final editKey = '$path#audioedit';
    final editing = ephemeral.get(editKey, false);

    // Owner adding (empty slot) OR replacing (via the overlay pencil) — both
    // live in any mode.
    if ((canAdd && url.isEmpty) || (canEdit && editing)) {
      return _AudioAddView(
        tok: tok,
        label: placeholder.isNotEmpty
            ? placeholder
            : (url.isEmpty ? 'Add a song' : 'Replace the song'),
        onPickFile: onPickFile,
        onWrite: (u) {
          onAction?.call('__owner_field_update__', {
            'key': writeKey,
            'value': u,
          });
          ephemeral.set(editKey, false);
        },
        onExit: url.isEmpty ? null : () => ephemeral.set(editKey, false),
      );
    }

    if (url.isEmpty) {
      // No track yet: a designed slot for bound players with a placeholder
      // (visitors see what's coming); bind-less empty players render nothing.
      if (!hasBind || placeholder.isEmpty) return const SizedBox.shrink();
      return Container(
        padding: tok.pad('relaxed'),
        decoration: BoxDecoration(
          color: tok.surfaceInset,
          borderRadius: tok.brFor('card'),
        ),
        child: Row(
          children: [
            Icon(Icons.music_note, size: 24, color: tok.textMuted),
            SizedBox(width: tok.space('snug')),
            Expanded(
              child: Text(
                placeholder,
                style: tok.bodyStyle('sm', color: tok.textMuted),
              ),
            ),
          ],
        ),
      );
    }

    final player = _AudioPlayerView(
      tok: tok,
      url: url,
      title: title,
      durationLabel: durationLabel,
      onReport: () => onAction?.call('__report_audio__', {'url': url}),
    );
    if (!canEdit) return player;
    // Owner: a small "Change" control overlaid on the player.
    return Stack(
      children: [
        player,
        Positioned(
          top: 4,
          right: 4,
          child: Material(
            color: Colors.black38,
            shape: const CircleBorder(),
            child: IconButton(
              icon: const Icon(Icons.edit, size: 16, color: Colors.white),
              tooltip: 'Change song',
              onPressed: () => ephemeral.set(editKey, true),
            ),
          ),
        ),
      ],
    );
  }

  // ==========================================================================
  // SOCIAL COMPONENTS — Guestbook / PhotoGallery / ProfileHeader. Valid on
  // any event.
  // ==========================================================================

  /// Guestbook: the MySpace classic in ONE node — a sign box + the entries,
  /// backed by a durable collection. Signing goes through the reserved
  /// __guestbook_sign__ intent (server stamps identity + caps length), so the
  /// AST wires nothing and entries can't be forged.
  Widget _guestbook(BuildContext context) {
    final tok = t(context);
    final collection = (node['collection'] ?? 'guestbook').toString();
    final ds = node['data_source'] ?? '\$state.$collection';
    final entries = StateResolver.resolveList(
      ds,
      state,
    ).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    // Newest first — ISO timestamps compare lexicographically.
    entries.sort(
      (a, b) =>
          '${b['created_at'] ?? ''}'.compareTo('${a['created_at'] ?? ''}'),
    );
    final limit = _optInt(node['limit']);
    final shown = (limit != null && limit > 0 && entries.length > limit)
        ? entries.sublist(0, limit)
        : entries;

    final title = StateResolver.resolveString(node['title'], state);
    return _GuestbookView(
      tok: tok,
      // COMPONENT-CONTRACT-PLAN §5: the guestbook's look.
      preset: partPreset(node),
      title: title,
      // The host retitles it in place, like a Heading (its title is hoisted
      // into the page's words – WALK-LOG Journeys 37 and 39).
      titleWidget: _maybeEditableText(
        context,
        display: title.isEmpty ? 'Guestbook' : title,
        style: tok.headingStyle('h3'),
        expr: node['title'],
        slot: 'title',
      ),
      placeholder: StateResolver.resolveString(node['placeholder'], state),
      entries: shown,
      emptyWidget: _inlineEmpty(context, node['empty']),
      isOwner: _hostViewer(state),
      onSign: (text) => onAction?.call('__guestbook_sign__', {
        'collection': collection,
        'text': text,
      }),
      // Owner moderation: remove an entry (goes through the gated owner
      // collection path). Visitors instead get a report hook.
      onDelete: (id) => onAction?.call('__owner_collection_op__', {
        'op': 'delete',
        'collection': collection,
        'id': id,
      }),
      // CRUD-PLAN §4C: a guest removes their OWN entry (the server's own-row
      // delete; a host still removes any through onDelete above).
      callerId: StateResolver.resolveString(r'$context.caller_id', state),
      onRemoveOwn: (id) => onAction?.call('__sticker_remove__', {
        'collection': collection,
        'id': id,
      }),
      onReport: (id) => onAction?.call('__report_guestbook__', {'id': id, 'collection': collection}),
    );
  }

  /// Reviews: the whole social-proof mechanic in ONE node — average + count
  /// header (computed here, no derived_keys), the review cards, and a
  /// "Leave a review" composer. Submitting goes through the reserved
  /// __review_submit__ intent (server stamps identity, clamps stars, caps
  /// length, rate-guards), so the AST wires nothing and a review can't be
  /// forged.
  Widget _reviews(BuildContext context) {
    final tok = t(context);
    final collection = (node['collection'] ?? 'reviews').toString();
    final ds = node['data_source'] ?? '\$state.$collection';
    final entries = StateResolver.resolveList(
      ds,
      state,
    ).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    // Newest first — ISO timestamps compare lexicographically.
    entries.sort(
      (a, b) =>
          '${b['created_at'] ?? ''}'.compareTo('${a['created_at'] ?? ''}'),
    );
    final count = entries.length;
    var avg = 0.0;
    if (count > 0) {
      var sum = 0.0;
      for (final e in entries) {
        final s = e['stars'];
        sum += s is num ? s.toDouble() : double.tryParse('$s') ?? 0;
      }
      avg = sum / count;
    }
    final limit = _optInt(node['limit']);
    final shown = (limit != null && limit > 0 && entries.length > limit)
        ? entries.sublist(0, limit)
        : entries;

    return _ReviewsView(
      titleEdit: _partTitleEdit(context),
      tok: tok,
      title: StateResolver.resolveString(node['title'], state),
      ctaLabel: StateResolver.resolveString(node['cta_label'], state),
      entries: shown,
      count: count,
      avg: avg,
      emptyWidget: _inlineEmpty(context, node['empty']),
      // Taking a review down is any host's (`owner_collection_op` is).
      isOwner: _hostViewer(state),
      isHost: _hostViewer(state),
      onSubmit: (stars, text) => onAction?.call('__review_submit__', {
        'collection': collection,
        'stars': stars,
        'text': text,
      }),
      // Owner moderation: remove a review (gated owner collection path, undo
      // offered by the host) behind a confirm. Visitors get a report hook.
      onDelete: (id) => _showConfirm(
        context,
        {
          'title': 'Remove this review?',
          'message': 'It will be removed from the page.',
          'confirm_label': 'Remove',
        },
        () => onAction?.call('__owner_collection_op__', {
          'op': 'delete',
          'collection': collection,
          'id': id,
        }),
      ),
      onReport: (id) => onAction?.call('__report_review__', {'id': id, 'collection': collection}),
    );
  }

  /// Waitlist: the fully-booked fallback in ONE node. Joining goes through
  /// the reserved __waitlist_join__ intent (identity + customer_token
  /// server-stamped, one spot per person via unique_by), a joined visitor
  /// sees their live position + Leave, and the owner works the numbered list
  /// in joining order. The AST wires nothing.
  Widget _waitlist(BuildContext context) {
    final tok = t(context);
    final collection = (node['collection'] ?? 'waitlist').toString();
    final ds = node['data_source'] ?? '\$state.$collection';
    final entries = StateResolver.resolveList(
      ds,
      state,
    ).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    // Joining order — first joined, first served.
    entries.sort(
      (a, b) =>
          '${a['created_at'] ?? ''}'.compareTo('${b['created_at'] ?? ''}'),
    );
    final callerId = StateResolver.resolveString(r'$context.caller_id', state);
    Map<String, dynamic>? mine;
    var minePos = 0;
    for (var i = 0; i < entries.length; i++) {
      if (callerId.isNotEmpty &&
          '${entries[i]['customer_token'] ?? ''}' == callerId) {
        mine = entries[i];
        minePos = i + 1;
        break;
      }
    }

    return _WaitlistView(
      titleEdit: _partTitleEdit(context),
      tok: tok,
      title: StateResolver.resolveString(node['title'], state),
      noteLabel: StateResolver.resolveString(node['note_label'], state),
      ctaLabel: StateResolver.resolveString(node['cta_label'], state),
      entries: entries,
      emptyWidget: _inlineEmpty(context, node['empty']),
      // The list, with Remove, is every host's (`owner_collection_op` is).
      isOwner: _hostViewer(state),
      mine: mine,
      minePos: minePos,
      onJoin: (note) => onAction?.call('__waitlist_join__', {
        'collection': collection,
        'note': note,
      }),
      onLeave: (id) => _showConfirm(
        context,
        {
          'title': 'Leave the waitlist?',
          'message': "You'll lose your spot in line.",
          'confirm_label': 'Leave',
        },
        () => onAction?.call('__waitlist_leave__', {
          'collection': collection,
          'id': id,
        }),
      ),
      // Owner "Done": remove the served row (gated owner collection path;
      // the host offers the undo snack).
      onRemove: (id) => onAction?.call('__owner_collection_op__', {
        'op': 'delete',
        'collection': collection,
        'id': id,
      }),
    );
  }

  /// DatePoll (events pivot, "tbd" pages): "which day works?" in one node.
  /// Candidate dates render as tappable rows with live vote counts; tapping
  /// toggles the viewer's own vote via the reserved __date_poll_vote__
  /// intent (identity server-stamped, one vote per person per date), and the
  /// OWNER gets a per-row "Lock in" that fires __date_poll_lock__ — the
  /// platform-side bridge that upgrades the page's lifecycle to dated. The
  /// AST wires nothing; rows arrive back through normal state sync.
  Widget _datePoll(BuildContext context) {
    final tok = t(context);
    final collection = (node['collection'] ?? 'date_votes').toString();
    final ds = node['data_source'] ?? '\$state.$collection';
    final votes = StateResolver.resolveList(
      ds,
      state,
    ).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();

    // Candidates: an inline list of ISO dates, or a binding to one. MULTIDAY-
    // PLAN §5: a candidate may also be a "first/last" range – the group
    // picking a weekend – read by the same rule the server uses.
    final rawOptions = node['options'];
    final candidates = <String>[];
    final resolvedOptions = rawOptions is String
        ? StateResolver.resolveList(rawOptions, state)
        : (rawOptions is List ? rawOptions : const []);
    for (final o in resolvedOptions) {
      final s = '$o'.trim();
      if (s.isNotEmpty && _DatePollView.parseOption(s) != null && !candidates.contains(s)) {
        candidates.add(s);
      }
    }
    // A range sorts by its first day, and before a single day that starts
    // the same morning ("2026-10-03" < "2026-10-03/…" as strings).
    candidates.sort();

    final callerId = StateResolver.resolveString(r'$context.caller_id', state);
    final countByDate = <String, int>{};
    final namesByDate = <String, List<String>>{};
    final mineByDate = <String, bool>{};
    for (final v in votes) {
      final d = '${v['date'] ?? ''}';
      if (d.isEmpty) continue;
      countByDate[d] = (countByDate[d] ?? 0) + 1;
      // Names arrive only for a viewer the event's guest-list gate admits;
      // everyone else gets the dates (so the counts hold) and no names.
      final name = '${v['name'] ?? ''}'.trim();
      if (name.isNotEmpty) (namesByDate[d] ??= <String>[]).add(name);
      // The server says which votes are ours (`mine`); a server from before
      // that sent every voter_key, so fall back to matching our own id.
      final mineFlag = v['mine'];
      final isMine = mineFlag is bool
          ? mineFlag
          : (callerId.isNotEmpty && '${v['voter_key'] ?? ''}' == '$callerId:$d');
      if (isMine) mineByDate[d] = true;
    }

    if (candidates.isEmpty) {
      return _inlineEmpty(context, node['empty']) ?? const SizedBox.shrink();
    }

    // WALK-LOG Journey 30: THE DAY IS SET. After the host locked one in the
    // poll stayed as it was – every row still offering "Lock in", guests
    // still voting on a decided weekend. Once the event has its day (a
    // lock-in makes it dated; a series' vote opens again each round) the
    // poll is the answer: the day that won, and nothing to tap. The server
    // refuses a late vote too.
    final lifecycle = StateResolver.resolveString(r'$context.event.lifecycle', state);
    if (lifecycle == 'dated' || lifecycle == 'multiple-day') {
      final day = StateResolver.resolveString(r'$context.event.date', state);
      final won = candidates.firstWhere(
        (c) => day.length >= 10 && c.startsWith(day.substring(0, 10)),
        orElse: () => '',
      );
      final title = StateResolver.resolveString(node['title'], state);
      return Container(
        key: const ValueKey('date-poll-settled'),
        padding: tok.pad('relaxed'),
        decoration: BoxDecoration(
          color: tok.surface,
          border: Border.all(color: tok.border),
          borderRadius: tok.brFor('card'),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (title.isNotEmpty) ...[
              Text(title, style: tok.bodyStyle('sm', color: tok.textMuted)),
              SizedBox(height: tok.space('xtight')),
            ],
            Row(
              children: [
                Icon(Icons.event_available, size: 20, color: tok.accentInk),
                SizedBox(width: tok.space('snug')),
                Expanded(
                  child: Text(
                    won.isNotEmpty ? _DatePollView.labelFor(won) : 'The date is set',
                    style: tok.bodyStyle('md', weight: 'semibold', color: tok.textStrong),
                  ),
                ),
              ],
            ),
            if (won.isNotEmpty && (countByDate[won] ?? 0) > 0) ...[
              SizedBox(height: tok.space('xtight')),
              Text(
                'Settled – ${countByDate[won] == 1 ? '1 vote' : '${countByDate[won]} votes'}',
                style: tok.bodyStyle('sm', color: tok.textMuted),
              ),
            ],
          ],
        ),
      );
    }

    // CROSS-EVENT AVAILABILITY — candidate days this viewer already has
    // something on. A range is busy when ANY of its days is.
    final busyByDate = <String, String>{};
    for (final cand in candidates) {
      for (final d in _DatePollView.daysOf(cand)) {
        final why = commitmentOn(state, d);
        if (why != null) {
          busyByDate[cand] = why;
          break;
        }
      }
    }

    return _DatePollView(
      titleEdit: _partTitleEdit(context),
      busyByDate: busyByDate,
      tok: tok,
      // COMPONENT-CONTRACT-PLAN §5: the vote's look, and the host's blocks
      // in its slots. Every look draws every slot.
      preset: partPreset(node),
      header: _partSlot(context, 'header', 0),
      aside: _partSlot(context, 'aside', 100),
      footer: _partSlot(context, 'footer', 200),
      title: StateResolver.resolveString(node['title'], state),
      candidates: candidates,
      countByDate: countByDate,
      namesByDate: namesByDate,
      mineByDate: mineByDate,
      isOwner: _hostViewer(state),
      onToggle: (date, on) => onAction?.call('__date_poll_vote__', {
        'collection': collection,
        'date': date,
        'on': on,
      }),
      onLock: (date) {
        // MULTIDAY-PLAN §5: a range locks in the first day AND the last.
        final days = _DatePollView.daysOf(date).length;
        final label = _DatePollView.labelFor(date);
        // ROUND-DAY-PLAN §3: on a series the vote picks THIS round's day, and
        // the series carries on – nothing becomes a dated event.
        final series = StateResolver.resolveString(r'$context.event.lifecycle', state) == 'recurring';
        _showConfirm(
          context,
          {
            'title': days > 1 ? 'Lock in these dates?' : 'Lock in this date?',
            'message': series
                ? '$label is the day for this one – everyone on it hears it, and the vote opens again for the next.'
                : days > 1
                    ? 'This becomes a $days-day event, $label – countdowns and reminders start from the first day.'
                    : 'This becomes a dated event on $label – countdowns and reminders start from it.',
            'confirm_label': 'Lock it in',
          },
          () => onAction?.call('__date_poll_lock__', {'date': date}),
        );
      },
    );
  }

  /// PlaceVote (owner, Sep 25 2026): "where shall we go?" in one node – the
  /// place's DatePoll. Guests put places up (the place search) and vote, one
  /// pick each; the host locks one in and it becomes the event's venue. Every
  /// write is a reserved __place_vote_*__ intent the platform authorizes and
  /// stamps; the rows (`kind` option | vote) arrive back through state sync,
  /// with `mine` on the viewer's own and other people's names cut by the
  /// node's `identity`.
  Widget _placeVote(BuildContext context) {
    final tok = t(context);
    final collection = (node['collection'] ?? 'place_votes').toString();
    final ds = node['data_source'] ?? '\$state.$collection';
    final rows = StateResolver.resolveList(ds, state).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    final callerId = StateResolver.resolveString(r'$context.caller_id', state);

    bool mineRow(Map<String, dynamic> r) {
      final flag = r['mine'];
      if (flag is bool) return flag;
      return callerId.isNotEmpty && '${r['voter_key'] ?? ''}'.startsWith('$callerId:');
    }

    final options = [for (final r in rows) if (r['kind'] == 'option') r];
    final votes = [for (final r in rows) if (r['kind'] == 'vote') r];
    final countBy = <String, int>{};
    final namesBy = <String, List<String>>{};
    String? myVote;
    for (final v in votes) {
      final o = '${v['option'] ?? ''}';
      if (o.isEmpty) continue;
      countBy[o] = (countBy[o] ?? 0) + 1;
      final name = '${v['name'] ?? ''}'.trim();
      if (name.isNotEmpty) (namesBy[o] ??= <String>[]).add(name);
      if (mineRow(v)) myVote = o;
    }

    final shown = [
      for (final o in options)
        _PlaceOption(
          id: '${o['id'] ?? ''}',
          place: '${o['place'] ?? ''}',
          address: '${o['address'] ?? ''}',
          votes: countBy['${o['id'] ?? ''}'] ?? 0,
          names: namesBy['${o['id'] ?? ''}'] ?? const [],
          mine: mineRow(o),
        ),
    ]..sort((a, b) => b.votes.compareTo(a.votes));

    return _PlaceVoteView(
      titleEdit: _partTitleEdit(context),
      tok: tok,
      // The date vote's looks and slots (owner, Sep 25 2026).
      preset: partPreset(node),
      header: _partSlot(context, 'header', 0),
      aside: _partSlot(context, 'aside', 100),
      footer: _partSlot(context, 'footer', 200),
      title: StateResolver.resolveString(node['title'], state),
      options: shown,
      myVote: myVote,
      isHost: _hostViewer(state),
      emptyWidget: _inlineEmpty(context, node['empty']),
      suggestField: onPlaceSearch == null
          ? null
          : _PlaceInputField(
              // A fresh field once the new place is on the list.
              key: ValueKey('place-vote-input:${options.length}'),
              tok: tok,
              ephemeral: ephemeral,
              pathKey: '$path/place_vote',
              current: '',
              placeholder: 'Put a place up…',
              search: onPlaceSearch!,
              onPick: (place) => onAction?.call('__place_vote_suggest__', {'collection': collection, 'place': place}),
            ),
      onVote: (id, on) => onAction?.call('__place_vote_vote__', {'collection': collection, 'option': id, 'on': on}),
      onRemove: (id) => _showConfirm(
        context,
        {'title': 'Take it off the list?', 'message': 'Any votes for it go with it.', 'confirm_label': 'Take it off'},
        () => onAction?.call('__place_vote_remove__', {'collection': collection, 'option': id}),
      ),
      onLock: (id, place) => _showConfirm(
        context,
        {
          'title': 'Lock in $place?',
          'message': "It becomes the event's place – everyone on it hears where it is, and the vote comes off the page.",
          'confirm_label': 'Lock it in',
        },
        () => onAction?.call('__place_vote_lock__', {'collection': collection, 'option': id, 'place': place}),
      ),
    );
  }

  /// NextUp (ROUNDS-PLAN §1): the block a series leads with. Every fact is
  /// the PLATFORM's — `$context.event` (the one projection of the next
  /// occurrence, the declared time and place, the cadence, the round) —
  /// and the two host affordances fire reserved intents the platform
  /// authorizes (`__next_up_edit__` opens the host's editor for date /
  /// time / place; `__epoch_rollover__` starts the next round). The AST
  /// wires nothing and stores nothing.
  Widget _nextUp(BuildContext context) {
    final tok = t(context);
    String ctx(String key) => StateResolver.resolveString('\$context.event.$key', state);
    // F13 (Journey 73): a one-day occurrence reads in the viewer's own
    // clock when it differs from the host's – their day, both ends, and the
    // host's start beside them. A span keeps the event's own days.
    final local = ctx('end_date').isEmpty && ctx('viewer_date').isNotEmpty;
    final date = local ? ctx('viewer_date') : ctx('date');
    final lifecycle = ctx('lifecycle');
    final isHost = StateResolver.resolveBool(r'$context.is_host', state) ||
        StateResolver.resolveBool(r'$context.is_owner', state);
    final round = StateResolver.resolve(r'$context.event.round', state);
    final hasEpochs = StateResolver.resolveBool(r'$context.event.has_epochs', state);
    final noteExpr = node['note'];
    final note = noteExpr == null ? '' : StateResolver.resolveString(noteExpr, state);
    return _NextUpView(
      titleEdit: _partTitleEdit(context),
      tok: tok,
      // COMPONENT-CONTRACT-PLAN §5: the card's look and its slots.
      preset: partPreset(node),
      header: _partSlot(context, 'header', 0),
      aside: _partSlot(context, 'aside', 100),
      footer: _partSlot(context, 'footer', 200),
      title: StateResolver.resolveString(node['title'], state),
      date: date,
      // MULTIDAY-PLAN §3: the last day of a several-day event, "" on one.
      endDate: ctx('end_date'),
      // Which day of the span the SERVER says it is, in the event's own day
      // (0 outside it, and on an older payload that carries none) – the rail
      // prints this same number, so the two cannot disagree.
      serverSpanDay: switch (StateResolver.resolve(r'$context.event.day_number', state)) {
        num n => n.toInt(),
        String s => int.tryParse(s) ?? 0,
        _ => 0,
      },
      lifecycle: lifecycle,
      cadence: ctx('cadence'),
      moved: StateResolver.resolveBool(r'$context.event.next_is_override', state),
      startTime: local ? ctx('viewer_start') : ctx('start_time'),
      endTime: local ? ctx('viewer_end') : ctx('end_time'),
      hostClock: local ? ctx('host_clock') : '',
      venue: node['show_place'] == false ? '' : ctx('venue'),
      showCountdown: node['show_countdown'] != false,
      note: note,
      empty: node['empty'] is String ? StateResolver.resolveString(node['empty'], state) : '',
      isHost: isHost,
      round: hasEpochs ? (round is int ? round : int.tryParse('$round') ?? 1) : null,
      hasPast: StateResolver.resolveBool(r'$context.event.has_past_rounds', state),
      roundReset: ctx('round_reset'),
      roundLabel: ctx('round_label'),
      // ROUND-DAY-PLAN: this round has no day yet ('week' | 'month'), and who
      // gives it one ('host' | 'guests') – the server's projection.
      dayTba: ctx('day_tba'),
      roundDay: ctx('round_day'),
      dayBy: ctx('day_by'),
      onEdit: () => onAction?.call('__next_up_edit__', const {}),
      onNextRound: () => onAction?.call('__epoch_rollover__', const {}),
      onHistory: () => onAction?.call('__epoch_history__', const {}),
    );
  }

  /// Rsvp (HOST-PLAN §1): the guest's answer in ONE node. The RESPONSE IS A
  /// PLATFORM FACT — the renderer reads only the `$rsvp` payload the channel
  /// ships (counts, lists, the viewer's own answer, open/closed, capacity)
  /// and fires the reserved __rsvp_set__ / __rsvp_set_for__ /
  /// __rsvp_close__ / __rsvp_open__ intents; identity, one-answer-per-
  /// person, the capacity and the deadline are all enforced server-side.
  /// The AST wires nothing. When the event is full and the node names a
  /// `waitlist` collection, the join affordance appears inline (the
  /// __waitlist_join__ intent — the Waitlist component's own path).
  // ── SEATING CHART (SEAT-PLAN §2) ────────────────────────────────────────
  //
  // Tables with a capacity, and who is at each one. The data model is the
  // QUOTA claim shape the platform already reads — a list of things with a
  // number needed, and a second list of fills keyed back to it — so a page
  // that declares the `claims` pointer over the same two lists gets the
  // organizer's desk, the unclaimed count and the chase for free, and this
  // block is only the picture.
  //
  // A guest takes a seat through the page's OWN action (identity stamped by
  // the executor, exactly like every other claim). A host seats somebody
  // ELSE through the reserved `claim_assign` event: that name has to be
  // resolved from the roster server-side, because a claim you can write under
  // another person's name is not a claim.
  Widget _seatingChart(BuildContext context) {
    final tok = t(context);
    final tables = StateResolver.resolveList(node['data_source'], state)
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final fills = StateResolver.resolveList(node['fills_source'], state)
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    final keyField = '${node['key_field'] ?? 'table_id'}';
    final labelField = '${node['label_field'] ?? 'label'}';
    final capacityField = '${node['capacity_field'] ?? 'seats'}';
    final whoField = '${node['who_field'] ?? 'name'}';
    // WALKS-37-40-PLAN §2 – A SEAT FOR EVERY HEAD: the seat row's field
    // holding how many it seats (Marta +1 is two chairs). Absent, one each.
    final qtyField = '${node['qty_field'] ?? ''}';
    int heads(Map<String, dynamic> fill) {
      if (qtyField.isEmpty) return 1;
      final n = _optInt(fill[qtyField]);
      return n != null && n > 0 ? n : 1;
    }

    // How many this viewer's own tap would seat – the server stamps the same.
    final party = qtyField.isEmpty
        ? 1
        : (_optInt(StateResolver.resolve(r'$context.caller_party', state)) ?? 1).clamp(1, 99);
    final claimAction = '${node['claim_action'] ?? ''}';
    final releaseAction = '${node['release_action'] ?? ''}';
    final isHost = StateResolver.resolveBool(r'$context.is_host', state) ||
        StateResolver.resolveBool(r'$context.is_owner', state);
    final callerId = StateResolver.resolveString(r'$context.caller_id', state);
    final callerName = StateResolver.resolveString(r'$context.caller_name', state);

    if (tables.isEmpty) {
      return _inlineEmpty(context, node['empty']) ??
          Text('No tables yet.', style: tok.bodyStyle('xs', color: tok.textMuted));
    }

    final byTable = <String, List<Map<String, dynamic>>>{};
    for (final fill in fills) {
      byTable.putIfAbsent('${fill[keyField] ?? ''}', () => []).add(fill);
    }

    bool isMine(Map<String, dynamic> fill) {
      final key = '${fill['member_key'] ?? ''}';
      if (key.isNotEmpty && callerId.isNotEmpty) return key == callerId;
      final who = '${fill[whoField] ?? ''}';
      return who.isNotEmpty && who == callerName;
    }

    final seated = fills.where(isMine).isNotEmpty;
    final total = tables.fold<int>(0, (sum, table) => sum + (_optInt(table[capacityField]) ?? 0));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if ('${node['title'] ?? ''}'.isNotEmpty || total > 0)
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('tight')),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    StateResolver.resolveString(node['title'], state),
                    style: tok.headingStyle('h4'),
                  ),
                ),
                if (total > 0)
                  Text('${fills.fold<int>(0, (n, f) => n + heads(f))} of $total seated',
                      style: tok.bodyStyle('xs', color: tok.textMuted)),
              ],
            ),
          ),
        LayoutBuilder(
          builder: (ctx, box) {
            // Two across on anything but a narrow device — a table card is
            // unreadable below about 160 logical pixels.
            final columns = box.maxWidth < 380 ? 1 : (box.maxWidth < 640 ? 2 : 3);
            final gap = tok.space('tight');
            final width = (box.maxWidth - gap * (columns - 1)) / columns;

            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final table in tables)
                  SizedBox(
                    width: width,
                    child: _seatingTable(
                      context: ctx,
                      tok: tok,
                      table: table,
                      occupants: byTable['${table['id'] ?? ''}'] ?? const [],
                      labelField: labelField,
                      capacityField: capacityField,
                      whoField: whoField,
                      heads: heads,
                      party: party,
                      isHost: isHost,
                      isMine: isMine,
                      seatedElsewhere: seated,
                      claimAction: claimAction,
                      releaseAction: releaseAction,
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _seatingTable({
    required BuildContext context,
    required DesignTokens tok,
    required Map<String, dynamic> table,
    required List<Map<String, dynamic>> occupants,
    required String labelField,
    required String capacityField,
    required String whoField,
    required int Function(Map<String, dynamic>) heads,
    required int party,
    required bool isHost,
    required bool Function(Map<String, dynamic>) isMine,
    required bool seatedElsewhere,
    required String claimAction,
    required String releaseAction,
  }) {
    final id = '${table['id'] ?? ''}';
    final capacity = _optInt(table[capacityField]) ?? 0;
    final taken = occupants.fold<int>(0, (n, o) => n + heads(o));
    final full = capacity > 0 && taken >= capacity;
    final mine = occupants.where(isMine).toList();
    final here = mine.isNotEmpty;
    // Room for the whole party, not only for one (the server refuses the
    // rest – this only says so before the tap).
    final fits = capacity <= 0 || taken + party <= capacity;

    return Container(
      padding: tok.pad('snug'),
      decoration: BoxDecoration(
        color: here ? tok.accentSoft : tok.surfaceInset,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: here ? tok.accent : tok.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('${table[labelField] ?? 'Table'}',
                    style: tok.bodyStyle('sm', weight: 'bold')),
              ),
              Text(capacity > 0 ? '$taken/$capacity' : '$taken',
                  style: tok.bodyStyle('xs', color: full ? tok.textMuted : tok.text)),
            ],
          ),
          SizedBox(height: tok.space('xtight')),
          if (occupants.isEmpty)
            Text('Empty', style: tok.bodyStyle('xs', color: tok.textMuted))
          else
            Wrap(
              spacing: tok.space('xtight'),
              runSpacing: tok.space('xtight'),
              children: [
                for (final occupant in occupants)
                  _seatChip(tok, occupant, whoField, isMine(occupant), isHost, id, heads(occupant)),
              ],
            ),
          SizedBox(height: tok.space('tight')),
          if (here && releaseAction.isNotEmpty)
            SizedBox(
              width: double.infinity,
              child: TextButton(
                onPressed: () => onAction?.call(releaseAction, {'id': id, 'table_id': id}),
                child: const Text('Leave this table'),
              ),
            )
          else if (!here && !full && claimAction.isNotEmpty && fits)
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonal(
                onPressed: () => onAction?.call(claimAction, {'id': id, 'table_id': id}),
                child: Text(seatedElsewhere ? 'Move here' : (party > 1 ? 'Take $party seats' : 'Take a seat')),
              ),
            )
          else if (!here && !full && claimAction.isNotEmpty)
            Text('Not enough seats for $party', style: tok.bodyStyle('xs', color: tok.textMuted))
          else if (full)
            Text('Full', style: tok.bodyStyle('xs', color: tok.textMuted)),
          if (isHost && !full)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _seatSomeone(context, id),
                icon: const Icon(Icons.person_add_alt, size: 16),
                label: const Text('Seat someone'),
              ),
            ),
        ],
      ),
    );
  }

  // DAYS-AND-SLOTS-PLAN §B7: which of the page's lists this chart seats
  // from (a page may have several) – its tables' own key.
  String get _seatingList => '${node['data_source'] ?? ''}'.replaceFirst(r'$state.', '').split('.').first;

  Widget _seatChip(
    DesignTokens tok,
    Map<String, dynamic> occupant,
    String whoField,
    bool mine,
    bool isHost,
    String tableId,
    int heads,
  ) {
    // "Marta +1" – the chairs her party fills, on her chip.
    final label = '${occupant[whoField] ?? occupant['name'] ?? 'Guest'}${heads > 1 ? ' +${heads - 1}' : ''}';

    return Chip(
      label: Text(mine ? '$label (you)' : label, style: tok.bodyStyle('xs')),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      backgroundColor: mine ? tok.accentSoft : tok.surface,
      side: BorderSide(color: mine ? tok.accent : tok.border),
      // Only a host can unseat someone else; your own seat is the page's own
      // "leave" action, which is stamped with your identity.
      onDeleted: isHost
          ? () => onAction?.call('__claim_assign__', {
                'list': _seatingList,
                'item': tableId,
                'claim_id': '${occupant['id'] ?? ''}',
              })
          : null,
      deleteIcon: const Icon(Icons.close, size: 14),
    );
  }

  void _seatSomeone(BuildContext context, String tableId) {
    final loadMembers = onListMembers;
    if (loadMembers == null) return;
    final tok = t(context);

    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: _ModalScope.useRootNavigator(context),
      backgroundColor: tok.surface,
      builder: (sheet) => SafeArea(
        child: FutureBuilder<List<Map<String, dynamic>>>(
          future: loadMembers(),
          builder: (ctx, snap) {
            final members = snap.data ?? const <Map<String, dynamic>>[];
            if (snap.connectionState != ConnectionState.done) {
              return Padding(padding: tok.pad('loose'), child: const Center(child: CircularProgressIndicator()));
            }
            if (members.isEmpty) {
              return Padding(
                padding: tok.pad('relaxed'),
                child: Text('Nobody on the guest list yet.', style: tok.bodyStyle('sm', color: tok.textMuted)),
              );
            }

            return ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: tok.pad('snug'),
                  child: Text('Who is sitting here?', style: tok.bodyStyle('sm', weight: 'bold')),
                ),
                for (final member in members)
                  ListTile(
                    dense: true,
                    title: Text('${member['signature_name'] ?? member['name'] ?? 'Member'}'),
                    onTap: () {
                      Navigator.of(sheet).pop();
                      onAction?.call('__claim_assign__', {
                        'list': _seatingList,
                        'item': tableId,
                        'member_key': '${member['user_id'] ?? member['id'] ?? ''}',
                      });
                    },
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  // COMPONENT-CONTRACT-PLAN §4: the RSVP's look. "preset" names it; an older
  // tree says "layout": "compact" instead, which is the same look. Anything
  // else is the card (the server's repair drops an unknown preset). One
  // reading for every part since §5 – `partPreset` in part_looks.dart.
  String _rsvpPreset() => partPreset(node);

  /// A platform part's slot, drawn as ordinary blocks. `base` keeps each
  /// slot's children on their own paths, so two slots never share one.
  ///
  /// In edit mode each block is addressable (…, "slots", <name>, i) and the
  /// slot ends in its own add area, so the host fills it the way they fill
  /// any section.
  List<Widget> _partSlot(BuildContext context, String name, int base) {
    final slots = node['slots'];
    final list = slots is Map ? slots[name] : null;
    final nodes = list is List ? list.whereType<Map>().toList() : <Map>[];
    final editable = onNodeOp != null && jsonPath != null && !chrome && EditScope.of(context);
    final built = <Widget>[
      for (var i = 0; i < nodes.length; i++)
        _child(
          context,
          nodes[i],
          base + i,
          slotJsonPath: editable ? [...jsonPath!, 'slots', name, i] : null,
          slotSiblings: nodes.length,
        ),
    ];
    if (editable) {
      built.add(_AddBlockButton(
        label: partSlotAddLabel('${node['type']}', name),
        onTap: () => onNodeOp!(
          'add_into',
          [...jsonPath!, 'slots', name, nodes.length],
          '${node['type']}',
          {'anchor': _anchorTextFor(node), 'slot': name},
        ),
      ));
    }
    return built;
  }

  Widget _rsvp(BuildContext context) {
    final registry = AnchorScope.maybeOf(context);
    final built = _rsvpBody(context);
    // Only the EVENT's Rsvp is the "See who" anchor; a per-session one
    // (ROUNDS-PLAN: `for`) sits inside a list row.
    final perSession = node['for'] != null;
    return registry == null || perSession
        ? built
        : _AnchorMarker(anchor: kRsvpAnchor, registry: registry, child: built);
  }

  Widget _rsvpBody(BuildContext context) {
    final tok = t(context);
    final raw = state[r'$rsvp'];
    var rsvp = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
    // ROUNDS-PLAN (sessions): "for" names the SESSION this block answers for
    // (a bound row id — "$run.id"); the payload's `items[key]` slice is the
    // truth then, and the event-level switches (capacity, deadline,
    // approval, needs, waitlist) do not apply.
    final forExpr = node['for'];
    final itemKey = forExpr == null ? '' : StateResolver.resolveString(forExpr, state);
    if (itemKey.isNotEmpty) {
      final items = rsvp['items'] is Map ? Map<String, dynamic>.from(rsvp['items'] as Map) : const <String, dynamic>{};
      final slice = items[itemKey] is Map ? Map<String, dynamic>.from(items[itemKey] as Map) : const <String, dynamic>{};
      // F77 (Journey 65): the server's word on THIS session – called off,
      // past, or the whole event off. A called-off run kept "You: Going" and
      // an open form until the write refused it; the card now says so, and
      // the answer they gave stays on it as what they said.
      final closedMap = rsvp['items_closed'] is Map ? rsvp['items_closed'] as Map : const {};
      final why = closedMap[itemKey]?.toString();
      rsvp = {
        'open': why == null,
        'closed_reason': why == null ? null : (why == 'past' ? 'over' : why),
        'closed_by_host': false,
        'privacy': rsvp['privacy'] ?? 'open',
        'lists_locked': rsvp['lists_locked'] == true,
        'plus_ones_max': rsvp['plus_ones_max'],
        'counts': slice['counts'] ?? const <String, dynamic>{},
        'going': slice['going'] ?? const [],
        'maybe': slice['maybe'] ?? const [],
        'no': slice['no'] ?? const [],
        'not_responded': const [],
        'pending': const [],
        'mine': slice['mine'],
        'needs': const <String, dynamic>{},
      };
    }
    final counts = rsvp['counts'] is Map
        ? Map<String, dynamic>.from(rsvp['counts'] as Map)
        : const <String, dynamic>{};
    final mine = rsvp['mine'] is Map ? Map<String, dynamic>.from(rsvp['mine'] as Map) : null;
    // CARE-PLAN §1: needs — counts for everyone, people for hosts, the
    // viewer's own (event copy or profile prefill) and the vocabulary.
    final needs = rsvp['needs'] is Map ? Map<String, dynamic>.from(rsvp['needs'] as Map) : const <String, dynamic>{};
    // PHASE-PLAN §2: how everyone is getting there. "asked" is the page's
    // own `transport` prop as the server read it, so a page that does not
    // ask gets no extra question and no extra line.
    final transport = rsvp['transport'] is Map
        ? Map<String, dynamic>.from(rsvp['transport'] as Map)
        : const <String, dynamic>{};
    // ASKS-PLAN §1: the host's own questions — the declaration as the server
    // normalized it, the viewer's own answers, what they still owe, and (for
    // hosts) the tally and the names. Never the page's `asks` prop directly:
    // the server is what decides which questions are askable.
    final asks = rsvp['asks'] is Map
        ? Map<String, dynamic>.from(rsvp['asks'] as Map)
        : const <String, dynamic>{};
    // GUESTS §1: whether this event wants the people being brought NAMED,
    // and the viewer's own names. Same rule as asks — the page declares
    // `guest_names`, the SERVER is what decides what is asked, so this reads
    // the payload and never the node.
    final guestsBlock = rsvp['guests'] is Map
        ? Map<String, dynamic>.from(rsvp['guests'] as Map)
        : const <String, dynamic>{};
    // VIRTUAL-PLAN §M4: which way each guest is coming, on a hybrid event.
    // Read from the PAYLOAD and never from the node, for a stronger reason
    // than asks and guest_names have — there is no node prop to read. The
    // platform's `channel` column is what asks.
    final cohort = rsvp['cohort'] is Map
        ? Map<String, dynamic>.from(rsvp['cohort'] as Map)
        : const <String, dynamic>{};
    // Accounts remember by default (the whole point is not repeating
    // yourself); a participant token is a device, so it asks.
    final callerId = StateResolver.resolveString(r'$context.caller_id', state);
    final isAccount = int.tryParse(callerId) != null;

    final rawOptions = node['options'];
    var options = <String>[];
    if (rawOptions is List) {
      options = rawOptions.map((o) => '$o').where((o) => const ['going', 'maybe', 'no'].contains(o)).toList();
    }
    if (options.isEmpty) options = const ['going', 'maybe', 'no'];

    final plusOnesMax = rsvp['plus_ones_max'];
    final plusOnesAllowed = node['plus_ones'] != false && plusOnesMax != 0;
    // TEAMS (TOURNAMENT-AND-MONEY-RULINGS §1): 2–6 when the RSVP plays in
    // teams (the event's card only – a session is not a team), else 0. The
    // server reads the same prop the same way (Autogenesis.Guests.team_size).
    final rawTeams = node['teams'];
    final teamN = rawTeams is int ? rawTeams : int.tryParse('${rawTeams ?? ''}') ?? 0;
    final teamSize = itemKey.isEmpty && teamN >= 2 && teamN <= 6 ? teamN : 0;
    final capacity = rsvp['capacity'];
    final spotsLeft = counts['spots_left'];
    final full = capacity is int && capacity > 0 && spotsLeft is int && spotsLeft <= 0;
    // The overflow is platform-owned: the payload names the collection the
    // line lives in — the page's own `waitlist` when it declared one, else
    // the reserved platform collection — plus the count, the viewer's
    // place, and (hosts) the rows. An empty name means no Rsvp/no payload.
    final wl = rsvp['waitlist'] is Map ? Map<String, dynamic>.from(rsvp['waitlist'] as Map) : const <String, dynamic>{};
    // A full event with no waiting list is the host's choice (Rsvp
    // "when_full": "closed", Oct 10 2026): the card says it is full and
    // offers nothing to join; the server refuses a join anyway.
    final waitlist = node['when_full'] == 'closed' ? '' : (wl['collection'] ?? node['waitlist'] ?? '').toString();

    List<Map<String, dynamic>> people(String key) {
      final v = rsvp[key];
      return v is List ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];
    }

    // UX-AUDIT-8 L2: something this viewer already has on, on this event's
    // own day. The scheduling instruments have asked since `Availability`
    // shipped; the RSVP card - where far more people commit to a day - never
    // did, though the data was already assembled, already privacy-safe and
    // already on the socket. One existing call on a card already being built.
    final eventDay = StateResolver.resolveString(r'$context.event.date', state);
    final parsedDay = eventDay.length >= 10 ? DateTime.tryParse(eventDay.substring(0, 10)) : null;
    final clashWith = parsedDay == null ? null : commitmentOn(state, parsedDay);
    // WALK-LOG journey 7: the preview draws the Afterwards page at a moment
    // after the event, but the payload is today's, so the card still asked
    // "Can you make it?" under "Thanks for coming". Only under a RendererClock
    // – a preview panel, or an edit-mode phase tab drawn at its phase's moment;
    // the real page reads the server.
    final panelOver = RendererClock.maybeOf(context) != null &&
        StateResolver.resolveString(r'$context.event.phase', state) == 'after';

    return _RsvpView(
      titleEdit: _partTitleEdit(context),
      tok: tok,
      clashWith: clashWith,
      title: StateResolver.resolveString(node['title'], state),
      noteLabel: StateResolver.resolveString(node['note_label'], state),
      options: options,
      showList: node['show_list'] != false,
      // EVENT-PAGE-PLAN §3: "compact" is the answer in the event's opening
      // banner – the buttons and one line, with who's coming a tap away.
      // COMPONENT-CONTRACT-PLAN §4: it is one of the part's presets now.
      compact: _rsvpPreset() == 'compact',
      preset: _rsvpPreset(),
      header: _partSlot(context, 'header', 0),
      aside: _partSlot(context, 'aside', 100),
      footer: _partSlot(context, 'footer', 200),
      plusOnesAllowed: plusOnesAllowed,
      plusOnesMax: plusOnesMax is int ? plusOnesMax : 10,
      teamSize: teamSize,
      isHost: StateResolver.resolveBool(r'$context.is_host', state) ||
          StateResolver.resolveBool(r'$context.is_owner', state),
      open: !panelOver && rsvp['open'] != false,
      closedByHost: !panelOver && rsvp['closed_by_host'] == true,
      closedReason: panelOver ? 'over' : rsvp['closed_reason']?.toString() ?? '',
      deadline: rsvp['deadline']?.toString(),
      capacity: capacity is int ? capacity : null,
      spotsLeft: spotsLeft is int ? spotsLeft : null,
      full: full,
      counts: counts,
      going: people('going'),
      maybe: people('maybe'),
      notResponded: people('not_responded'),
      pending: people('pending'),
      listsLocked: rsvp['lists_locked'] == true,
      privacy: '${rsvp['privacy'] ?? 'open'}',
      listLevel: '${rsvp['list_level'] ?? rsvp['privacy'] ?? 'open'}',
      listRevealAt: '${rsvp['list_reveal_at'] ?? ''}',
      mine: mine,
      // "empty" is a plain line here (the doctrine's shape); a map spec
      // still works through the shared inline empty state.
      emptyWidget: node['empty'] is String
          ? Text(
              StateResolver.resolveString(node['empty'], state),
              style: tok.bodyStyle('xs', color: tok.textMuted),
            )
          : _inlineEmpty(context, node['empty']),
      hasWaitlist: waitlist.isNotEmpty,
      waitlist: wl,
      needs: needs,
      // A per-session Rsvp answers attendance, never travel — the payload
      // slice above is deliberately event-level only.
      transport: itemKey.isEmpty ? transport : const <String, dynamic>{},
      // Questions are asked once about the EVENT, so a session block carries
      // none — the same rule as travel, one line above.
      asks: itemKey.isEmpty ? asks : const <String, dynamic>{},
      // GUESTS §1: who each guest is bringing, by name. An event-level
      // question like travel and the host's own — a session block carries
      // none, because who you bring is about coming to the event.
      guests: itemKey.isEmpty ? guestsBlock : const <String, dynamic>{},
      // Event-level like travel and the questions: turning up to ONE session
      // of a hybrid series is not a separate decision about the room.
      cohort: itemKey.isEmpty ? cohort : const <String, dynamic>{},
      // MULTIDAY-PLAN §4: "Which days?" – the payload's reading, never the
      // node's `days` prop (the server also knows whether the event runs
      // several days). Event-level: a session is one day already.
      days: itemKey.isEmpty && rsvp['days'] is Map
          ? Map<String, dynamic>.from(rsvp['days'] as Map)
          : const <String, dynamic>{},
      // VIRTUAL-PLAN §4.2. Event-level: a per-session block is one occurrence
      // of something whose size is the event's, not its own.
      roster: itemKey.isEmpty ? '${rsvp['roster'] ?? 'tally'}' : 'tally',
      isAccount: isAccount,
      // The code is the EVENT's, never a session's.
      checkIn: itemKey.isEmpty && raw is Map && raw['check_in'] is Map
          ? Map<String, dynamic>.from(raw['check_in'] as Map)
          : const <String, dynamic>{},
      onShowCheckIn: itemKey.isEmpty ? () => onAction?.call('__check_in_code__', const <String, dynamic>{}) : null,
      // UX-AUDIT-2 H2: the viewer's own calendar link, server-set on their
      // answer when they are coming or maybe coming.
      // UX-AUDIT-2 M5: the guest's private line to the hosts, and whether
      // the newest word in it is the host's.
      hostThread: itemKey.isEmpty && raw is Map && raw['host_thread'] is Map
          ? Map<String, dynamic>.from(raw['host_thread'] as Map)
          : null,
      onMessageHost: itemKey.isEmpty ? () => onAction?.call('__host_thread__', const <String, dynamic>{}) : null,
      // UX-AUDIT-3 M6: "every week" on a series (server-set `every_offered`).
      // The answer rides with what is already stored – plus-ones and note –
      // because an answer write replaces them.
      // UX-AUDIT-4 M3: the answer the guest tapped in their email, which the
      // screen puts in state as `$email_answer` until it is sent or put away.
      // The event's own card only – a session's block is not what they
      // answered.
      preselect: itemKey.isEmpty && state[r'$email_answer'] is String ? state[r'$email_answer'] as String : null,
      hostName: StateResolver.resolveString(r'$context.owner_name', state),
      onPreselect: (event, answer) =>
          onAction?.call('__email_answer__', {'event': event, 'answer': answer}),
      // UX-AUDIT-5 M2: the day moved after this guest said yes or maybe – the
      // server marks their own answer (`before_move`) and sends the question
      // in the host's words. The event's card only; a session is one day.
      movedQuestion: itemKey.isEmpty && mine?['before_move'] == true && rsvp['moved'] is Map
          ? '${(rsvp['moved'] as Map)['question'] ?? ''}'
          : null,
      every: raw is Map && raw['every'] == true,
      // UX-AUDIT-7 H3: the platform has stopped stating their standing yes for
      // them. Event-level only, like `every` itself.
      everyDormant: itemKey.isEmpty && raw is Map && raw['every_dormant'] == true,
      // UX-AUDIT-7 M1: what it costs, formatted in the event's own currency,
      // for the Going step. Empty when the event declares no price, which is
      // most of them.
      costLine: _costLine(state, teamSize),
      // SETTINGS-PLAN §4: CHIP-IN, the platform's own way to pay the cost –
      // the event's card only (a session is not a separate price).
      chipIn: itemKey.isEmpty ? _chipIn(state) : null,
      onChipIn: itemKey.isEmpty ? (event, props) => onAction?.call('__chip_in__', {'event': event, ...props}) : null,
      everyLabel: _everyLabel(StateResolver.resolveString(r'$context.event.cadence', state)),
      onEvery: itemKey.isEmpty && raw is Map && raw['every_offered'] == true
          ? (on) => onAction?.call('__rsvp_set__', {
                'status': on ? 'going' : '${mine?['status'] ?? 'going'}',
                'plus_ones': mine?['plus_ones'] is int ? mine!['plus_ones'] : 0,
                'note': '${mine?['note'] ?? ''}',
                'every': on,
              })
          : null,
      onAddToCalendar: itemKey.isEmpty && raw is Map && '${raw['ics_url'] ?? ''}'.isNotEmpty
          ? () => onAction?.call('__add_to_calendar__', {'url': '${raw['ics_url']}'})
          : null,
      onAnswer: (status, plusOnes, note, needs, remember, transport, spareSeats, shareTransport, answers,
              guests, mode, days, companions, team) =>
          onAction?.call('__rsvp_set__', {
        'status': status,
        'plus_ones': plusOnes,
        'note': note,
        if (itemKey.isNotEmpty) 'item': itemKey,
        // Sent only from the Going step (a map, possibly empty = nothing to
        // note); Maybe/No/clear leave what's stored.
        if (needs != null && itemKey.isEmpty) 'needs': needs,
        if (needs != null && itemKey.isEmpty) 'remember': remember,
        // Same rule: only ever sent from the step, so a Maybe or a host
        // answering for someone never wipes how they said they'd get there.
        if (transport != null && itemKey.isEmpty) 'transport': transport,
        if (transport != null && itemKey.isEmpty) 'spare_seats': spareSeats,
        // P2P-PLAN §2: consent rides with the travel answer and nothing else,
        // so only the guest's own Going step can ever set it. Absent leaves
        // the column alone – a host answering for somebody cannot turn it on.
        if (transport != null && itemKey.isEmpty) 'share_transport': shareTransport,
        // ASKS-PLAN §1: same rule again — the step sends them or nothing
        // does, so no other write can blank an answer.
        if (answers != null && itemKey.isEmpty) 'answers': answers,
        // GUESTS §1: and once more. Sent only from the step, so a Maybe or a
        // host answering for somebody never blanks the names a guest gave.
        if (guests != null && itemKey.isEmpty) 'guests': guests,
        // VIRTUAL-PLAN §M4: and once more. Absent leaves the column alone, so
        // a Maybe never wipes which way somebody said they were coming.
        if (mode != null && itemKey.isEmpty) 'mode': mode,
        // MULTIDAY-PLAN §4: and the days of a several-day event. Absent
        // leaves the stored pick alone, so a Maybe never wipes it.
        if (days != null && itemKey.isEmpty) 'days': days,
        // UX-AUDIT-6 M1: the plus-ones who left an email, from the step only.
        if (companions != null && itemKey.isEmpty) 'companions': companions,
        // TEAMS: the team's name, from a team RSVP's Going step only.
        if (team != null && itemKey.isEmpty) 'team': team,
      }),
      // Answering the questions alone, for somebody who is already coming.
      onAnswerQuestions: (answers) => onAction?.call('__rsvp_answer__', {'answers': answers}),
      onAnswerFor: (memberKey, status) => onAction?.call('__rsvp_set_for__', {
        'member_key': memberKey,
        'status': status,
        if (itemKey.isNotEmpty) 'item': itemKey,
      }),
      // Questions belong to the EVENT, so this never carries an item key.
      onAnswerQuestionsFor: (memberKey, answers) =>
          onAction?.call('__rsvp_answer_for__', {
        'member_key': memberKey,
        'answers': answers,
      }),
      onNumberInOrder: itemKey.isEmpty
          ? (questionKey) => onAction?.call('__rsvp_number_in_order__', {'key': questionKey})
          : null,
      onOpenPerson: (memberKey) =>
          onAction?.call('__person_card__', {'member_key': memberKey}),
      onApprove: (memberKey, decision) => onAction?.call('__rsvp_approve__', {
        'member_key': memberKey,
        'decision': decision,
      }),
      // F83 (Journey 65): a session's answers are not the event's – closing
      // the event never gated them (ROUNDS-PLAN, sessions), so its card does
      // not offer the switch, or promise that late yeses wait for the host.
      onToggleOpen: itemKey.isNotEmpty ? null : (open) => _showConfirm(
        context,
        {
          'title': open ? 'Reopen RSVPs?' : 'Close RSVPs?',
          'message': open
              ? 'Guests can answer again.'
              // WALK 2026-10-09 F10: what closing really does (UX-AUDIT-6
              // M4). Going lower is always taken; anything higher waits on the
              // host. The old line said guests could change nothing.
              : "Until you reopen, a late yes or a bigger party comes to you to let in – anyone already in can still say they can't make it or bring fewer. You can still answer for someone.",
          'confirm_label': open ? 'Reopen' : 'Close',
        },
        () => onAction?.call(open ? '__rsvp_open__' : '__rsvp_close__', const {}),
      ),
      onJoinWaitlist: waitlist.isEmpty
          ? null
          : (note, {party}) => onAction?.call('__waitlist_join__', {
                'collection': waitlist,
                'note': note,
                if (party != null) 'party': party,
              }),
      // DAYS-AND-SLOTS-PLAN §A2: a place in line for full days.
      onWaitForDays: waitlist.isEmpty
          ? null
          : (days) => onAction?.call('__waitlist_join__', {
                'collection': waitlist,
                'note': '',
                'days': days,
              }),
      onLeaveWaitlist: waitlist.isEmpty
          ? null
          : (id) => onAction?.call('__waitlist_leave__', {
                'collection': waitlist,
                'id': id,
              }),
      onAdmit: waitlist.isEmpty || itemKey.isNotEmpty
          ? null
          : (memberKey) => onAction?.call('__waitlist_admit__', {'member_key': memberKey}),
    );
  }

  /// StatusFlow: the status pipeline over a collection in ONE node —
  /// per-stage count strip, renderer-owned filter chips (ephemeral view
  /// state), and rows with a toned stage badge + an advance button that
  /// walks "stages" in order. Advancing fires advance_action with
  /// {id, value, from, at_field} — the app wires ONE action for every
  /// transition; the stages vocabulary stays closed here.
  Widget _statusFlow(BuildContext context) {
    final tok = t(context);
    final data = StateResolver.resolveList(
      node['data_source'],
      state,
    ).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    final statusField = (node['status_field'] ?? 'status').toString();
    final advanceAction = node['advance_action'] as String?;
    final iterator = node['iterator'] as String? ?? 'item';
    final template = node['template'];

    // The closed stage vocabulary, in walking order.
    final stages = <Map<String, dynamic>>[];
    final rawStages = node['stages'];
    if (rawStages is List) {
      for (final s in rawStages) {
        stages.add(
          s is Map
              ? Map<String, dynamic>.from(s)
              : {'value': '$s', 'label': '$s'},
        );
      }
    }
    if (stages.isEmpty) return const SizedBox.shrink();
    String stageValue(Map s) => '${s['value'] ?? ''}';
    String stageLabel(Map s) => StateResolver.resolveString(
      s['label'] ?? s['value'],
      state,
    );
    String stageTone(Map s) => (s['tone'] as String?) ?? 'neutral';
    int stageIdx(String v) => stages.indexWhere((s) => stageValue(s) == v);
    Map<String, dynamic>? nextStage(int idx) {
      if (idx < 0) return stages.first;
      final explicit = stages[idx]['next'];
      if (explicit != null) {
        final j = stageIdx('$explicit');
        return j >= 0 ? stages[j] : null;
      }
      return idx + 1 < stages.length ? stages[idx + 1] : null;
    }

    // Who may advance: the app's advance action still authorizes server-side;
    // this only decides whether to DRAW the buttons.
    final visibleTo = (node['advance_visible_to'] ?? 'owner').toString();
    // "owner" here means the hosting team, as the co-host sweep made the
    // advance action host_only.
    final isOwner = _hostViewer(state);
    final isMember = StateResolver.resolveBool(r'$context.is_member', state);
    final canAdvance =
        advanceAction != null &&
        (visibleTo == 'all' ||
            (visibleTo == 'members' && (isMember || isOwner)) ||
            (visibleTo == 'owner' && isOwner));

    // Renderer-owned filter selection (ephemeral, never synced).
    final sel = ephemeral.get<String>('$path#sfv', '');
    final view = sel.isEmpty
        ? data
        : data.where((r) => '${r[statusField] ?? ''}' == sel).toList();

    Widget stageBadge(Map<String, dynamic> stage, {String? rawValue}) {
      final tone = rawValue == null ? stageTone(stage) : 'neutral';
      final label = rawValue ?? stageLabel(stage);
      return Container(
        padding: EdgeInsets.symmetric(
          horizontal: tok.space('tight'),
          vertical: tok.space('xtight') * 0.6,
        ),
        decoration: Variants.badgeDecoration(tok, 'soft', tone),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            fontFamily: tok.bodyFamily,
            color: Variants.badgeTextColor(tok, 'soft', tone),
          ),
        ),
      );
    }

    Widget defaultRow(Map<String, dynamic> row) {
      final title =
          '${row[node['title_field'] ?? 'x'] ?? row['title'] ?? row['name'] ?? row['label'] ?? row['id'] ?? ''}';
      final subField = node['subtitle_field'] as String?;
      final sub = subField != null ? '${row[subField] ?? ''}' : '';
      final current = '${row[statusField] ?? ''}';
      final idx = stageIdx(current);
      final next = nextStage(idx);
      final terminal = next == null;

      void fireAdvance() {
        final nv = stageValue(next!);
        void fire() => onAction?.call(advanceAction!, {
          'id': row['id'],
          'value': nv,
          'from': current,
          'at_field': '${nv}_at',
        });
        // Entering the FINAL stage is the terminal move — confirm it.
        if (stageIdx(nv) == stages.length - 1) {
          _showConfirm(context, {
            'title': 'Move to ${stageLabel(next)}?',
            'message': 'This marks it as ${stageLabel(next).toLowerCase()}.',
            'confirm_label': stageLabel(next),
            'tone': 'accent',
          }, fire);
        } else {
          fire();
        }
      }

      return Container(
        padding: tok.pad('snug'),
        decoration: BoxDecoration(
          color: tok.surface,
          borderRadius: tok.brFor('card'),
          border: Border.all(color: tok.border),
        ),
        // RENDER-PLAN part 2: the badge and the advance button drop under the
        // title on a narrow row at large text (20px over at iOS's 3.1x).
        child: _besideOrUnder(
          tok,
          lead: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tok.bodyStyle('sm', weight: 'semibold'),
              ),
              if (sub.isNotEmpty)
                Text(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tok.bodyStyle('xs', color: tok.textMuted),
                ),
            ],
          ),
          trailing: [
            idx >= 0
                ? stageBadge(stages[idx])
                : stageBadge(stages.first, rawValue: current),
            if (canAdvance && !terminal)
              FilledButton.tonal(
                onPressed: fireAdvance,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                child: Text('→ ${stageLabel(next)}'),
              ),
          ],
        ),
      );
    }

    Widget buildRow(int i) {
      final row = view[i];
      if (template is Map) {
        final rowState = Map<String, dynamic>.from(state);
        rowState['\$item'] = row;
        // Kanban binds its template rows under BOTH $item and $card, and the
        // gallery exemplars use $card there — so the generator learns $card as
        // "the row inside a template" and reaches for it here too. It used to
        // resolve to nothing, which paints every bound Text in the row EMPTY
        // (only literal labels survive) with no error anywhere. Alias it so the
        // two template-bearing components agree; $item stays canonical.
        rowState['\$card'] = row;
        rowState['\$$iterator'] = row;
        return _RenderNode(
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
          path: '$path/$iterator[$i]',
        );
      }
      return defaultRow(row);
    }

    final title = StateResolver.resolveString(node['title'], state);
    final showCounts = node['show_counts'] != false;

    Widget countChip({
      required String label,
      required int count,
      required String tone,
      required String value,
    }) {
      final selected = sel == value;
      return GestureDetector(
        onTap: () => ephemeral.set('$path#sfv', selected ? '' : value),
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: tok.space('snug'),
            vertical: tok.space('xtight'),
          ),
          decoration: BoxDecoration(
            color: selected ? tok.toneColor(tone) : tok.surfaceInset,
            borderRadius: tok.brFor('control'),
          ),
          child: Text(
            '$label · $count',
            style: tok.bodyStyle(
              'xs',
              weight: selected ? 'semibold' : 'normal',
              color: selected ? tok.onTone(tone) : tok.textMuted,
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (title.isNotEmpty) ...[
          _partTitle(context, 'title', title, tok.headingStyle('h3')) ?? Text(title, style: tok.headingStyle('h3')),
          SizedBox(height: tok.space('snug')),
        ],
        if (showCounts) ...[
          Wrap(
            spacing: tok.space('xtight'),
            runSpacing: tok.space('xtight'),
            children: [
              countChip(
                label: 'All',
                count: data.length,
                tone: 'accent',
                value: '',
              ),
              for (final s in stages)
                countChip(
                  label: stageLabel(s),
                  count: data
                      .where((r) => '${r[statusField] ?? ''}' == stageValue(s))
                      .length,
                  tone: stageTone(s),
                  value: stageValue(s),
                ),
            ],
          ),
          SizedBox(height: tok.space('snug')),
        ],
        if (view.isEmpty)
          _inlineEmpty(context, node['empty']) ??
              Padding(
                padding: tok.pad('normal'),
                child: Center(
                  child: Text(
                    sel.isEmpty ? 'Nothing here yet.' : 'Nothing in this stage.',
                    style: tok.bodyStyle('sm', color: tok.textMuted),
                  ),
                ),
              )
        else
          for (var i = 0; i < view.length; i++)
            Padding(
              padding: EdgeInsets.only(
                bottom: i < view.length - 1 ? tok.space('snug') : 0,
              ),
              child: buildRow(i),
            ),
      ],
    );
  }

  /// OpenSign: the open/closed mechanic in ONE node over one well-named
  /// $state boolean. Toned OPEN/CLOSED badge, a warning banner for visitors
  /// while closed, and — owner only — the Pause/Resume toggle (closing asks
  /// confirm). The write goes through the platform's owner-gated field path
  /// (__owner_field_update__), so the AST wires no actions.
  Widget _openSign(BuildContext context) {
    final tok = t(context);
    final bindKey = (node['bind'] ?? '')
        .toString()
        .replaceFirst(r'$state.', '');
    if (bindKey.isEmpty) return const SizedBox.shrink();
    // A CALLED-OFF EVENT IS CLOSED (walk Oct 10 2026, F21): the kitchen was
    // called off and its sign still said Taking orders. The platform's own
    // banner says why, so the closed message is not shown under it. The
    // host still sees their switch as they left it.
    final calledOff = _calledOffForViewer(state);
    final open = !calledOff && StateResolver.resolveBool('\$state.$bindKey', state);
    final isOwner = _hostViewer(state);
    final title = StateResolver.resolveString(node['title'], state);
    final openLabel = StateResolver.resolveString(
      node['open_label'],
      state,
    ).isEmpty
        ? 'OPEN'
        : StateResolver.resolveString(node['open_label'], state);
    final closedLabel = StateResolver.resolveString(
      node['closed_label'],
      state,
    ).isEmpty
        ? 'CLOSED'
        : StateResolver.resolveString(node['closed_label'], state);
    final closedMessage = StateResolver.resolveString(
      node['closed_message'],
      state,
    );

    void write(bool value) =>
        onAction?.call('__owner_field_update__', {'key': bindKey, 'value': value});

    void toggle() {
      if (open) {
        // Closing is the disruptive move — visitors will see the notice.
        _showConfirm(
          context,
          node['confirm'] ??
              {
                'title': 'Close for now?',
                'message': closedMessage.isEmpty
                    ? 'Visitors will see a closed notice until you reopen.'
                    : closedMessage,
                'confirm_label': 'Close',
              },
          () => write(false),
        );
      } else {
        write(true);
      }
    }

    final tone = open ? 'success' : 'danger';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            // RENDER-PLAN: badge and title share what the owner's button
            // leaves, and the title drops under the badge when both do not
            // fit — at 2.0x text the badge alone outgrew the row.
            Expanded(
              child: _inlineRun(tok, [
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: tok.space('snug'),
                    vertical: tok.space('xtight'),
                  ),
                  decoration: Variants.badgeDecoration(tok, 'solid', tone),
                  child: Text(
                    open ? openLabel : closedLabel,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.8,
                      fontFamily: tok.bodyFamily,
                      color: Variants.badgeTextColor(tok, 'solid', tone),
                    ),
                  ),
                ),
                if (title.isNotEmpty)
                  _partTitle(context, 'title', title, tok.bodyStyle('sm', weight: 'semibold')) ??
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tok.bodyStyle('sm', weight: 'semibold'),
                      ),
              ]),
            ),
            if (isOwner)
              TextButton(
                onPressed: toggle,
                child: Text(open ? 'Pause' : 'Resume'),
              ),
          ],
        ),
        if (!open && !calledOff && closedMessage.isNotEmpty) ...[
          SizedBox(height: tok.space('tight')),
          Container(
            width: double.infinity,
            padding: tok.pad('snug'),
            decoration: BoxDecoration(
              color: tok.toneColor('warning').withOpacity(0.12),
              borderRadius: tok.brFor('card'),
              border: Border.all(
                color: tok.toneColor('warning').withOpacity(0.4),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.schedule,
                  size: 16,
                  color: tok.toneInk('warning'),
                ),
                SizedBox(width: tok.space('tight')),
                Expanded(
                  child: Text(closedMessage, style: tok.bodyStyle('sm')),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _currently(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String?;
    if (bind == null || bind.isEmpty) return const SizedBox.shrink();
    final (readPath, writeKey) = _RenderNode._videoBindPaths(bind);

    final rows = StateResolver.resolveList(
      readPath,
      state,
    ).whereType<Map>().toList();
    // Any host fills "Currently" (the server's `currently_add` is any host's).
    final isPageOwner = _hostViewer(state) && onAction != null;

    void removeRow(dynamic id) {
      onAction?.call('__owner_field_update__', {
        'key': writeKey,
        'value': rows.where((r) => r['id'] != id).toList(),
      });
    }

    void openAddSheet() {
      showAdaptiveSheet<void>(
        context: context,
        useRootNavigator: _ModalScope.useRootNavigator(context),
        showDragHandle: true,
        maxWidth: 420,
        builder: (ctx) => _CurrentlyAddSheet(
          tokens: tok,
          kinds: _RenderNode._currentlyKinds,
          onAdd: (kind, title) => onAction?.call('__currently_add__', {
            'key': writeKey,
            'kind': kind,
            'title': title,
          }),
        ),
      );
    }

    Widget tile(Map r) {
      final image = (r['image'] ?? '').toString();
      final kind = (r['kind'] ?? 'other').toString();
      final emoji = _RenderNode._currentlyKinds
          .firstWhere((k) => k.$1 == kind, orElse: () => _RenderNode._currentlyKinds.last)
          .$2;
      return SizedBox(
        width: 96,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox(
                    width: 96,
                    height: 128,
                    child: image.isEmpty
                        ? Container(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [tok.accentBand, tok.surfaceInset],
                              ),
                            ),
                            child: Center(
                              child: Text(
                                emoji,
                                style: const TextStyle(fontSize: 30),
                              ),
                            ),
                          )
                        : CachedNetworkImage(
                            imageUrl: image,
                            fit: BoxFit.cover,
                            errorWidget: (_, __, ___) => Container(
                              color: tok.surfaceInset,
                              child: Center(
                                child: Text(
                                  emoji,
                                  style: const TextStyle(fontSize: 30),
                                ),
                              ),
                            ),
                          ),
                  ),
                ),
                if (isPageOwner)
                  Positioned(
                    top: 2,
                    right: 2,
                    child: InkWell(
                      onTap: () => removeRow(r['id']),
                      borderRadius: BorderRadius.circular(999),
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.55),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.close,
                          size: 12,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            SizedBox(height: tok.space('xtight')),
            Text(
              (r['title'] ?? '').toString(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: tok.bodyStyle('sm', weight: 'semibold', color: tok.text),
            ),
          ],
        ),
      );
    }

    Widget addTile() => InkWell(
      onTap: openAddSheet,
      borderRadius: BorderRadius.circular(10),
      child: CustomPaint(
        painter: _DashedBorderPainter(color: tok.accent, radius: 10),
        child: SizedBox(
          width: 96,
          height: 128,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.add_rounded, color: tok.accentInk),
              Text('Add', style: tok.bodyStyle('sm', color: tok.accentInk)),
            ],
          ),
        ),
      ),
    );

    if (rows.isEmpty && !isPageOwner) {
      final empty = StateResolver.resolveString(node['empty'], state);
      return empty.isEmpty
          ? const SizedBox.shrink()
          : Text(empty, style: tok.bodyStyle('md', color: tok.textMuted));
    }

    // The owner's "+ Add" tile rides INSIDE the last kind's Wrap so it sits
    // beside the final item instead of claiming a whole extra row below the
    // groups. It only stands alone when there are no items at all.
    final nonEmptyKinds = _RenderNode._currentlyKinds
        .where((k) => rows.any((r) => (r['kind'] ?? 'other') == k.$1))
        .toList();
    final groups = <Widget>[];
    for (final (kind, emoji, label) in nonEmptyKinds) {
      final inKind = rows.where((r) => (r['kind'] ?? 'other') == kind).toList();
      final last = kind == nonEmptyKinds.last.$1;
      groups.addAll([
        Text(
          '$emoji  $label',
          style: tok.bodyStyle('sm', weight: 'semibold', color: tok.textMuted),
        ),
        SizedBox(height: tok.space('tight')),
        Wrap(
          spacing: tok.space('snug'),
          runSpacing: tok.space('snug'),
          children: [
            for (final r in inKind) tile(r),
            if (isPageOwner && last) addTile(),
          ],
        ),
        SizedBox(height: tok.space('normal')),
      ]);
    }
    if (isPageOwner && nonEmptyKinds.isEmpty) groups.add(addTile());

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: groups,
    );
  }

  /// StickerWall: the modern guestbook — any visitor leaves ONE-tap emoji
  /// stickers that scatter into a collage (position/rotation derived
  /// deterministically from each entry's id, so every client sees the same
  /// wall without storing layout). Signing rides the same identity-stamped,
  /// rate-guarded path as the Guestbook (__guestbook_sign__).
  Widget _stickerWall(BuildContext context) {
    final tok = t(context);
    final collection = (node['collection'] ?? 'stickers').toString();
    // WHO SEES WHO LEFT IT is the wall's `identity` (hosts | everyone,
    // default everyone). The server strips `name` from every copy the level
    // does not allow (Autogenesis.GuestNames) and hands each row a "mine"
    // flag, so a name present here is a name this viewer may see.
    final isOwner = _hostViewer(state);
    final identity =
        node['identity']?.toString() == 'hosts' ? 'hosts' : 'everyone';
    final rows = StateResolver.resolveList(
      node['data_source'] ?? '\$state.$collection',
      state,
    ).whereType<Map>().toList();

    // Latest 60 render; the count badge carries the rest of the story.
    final shown = rows.length > 60 ? rows.sublist(rows.length - 60) : rows;
    // COMPONENT-CONTRACT-PLAN §5: the wall's look – scattered (the default),
    // tidy rows, or scattered large on the event's colour. Leaving,
    // removing and who sees who left it are the same in every look.
    final preset = partPreset(node);
    final band = preset == 'band';
    final stickerSize = band ? 36.0 : 30.0;

    void openPicker() {
      showAdaptiveSheet<void>(
        context: context,
        useRootNavigator: _ModalScope.useRootNavigator(context),
        showDragHandle: true,
        maxWidth: 380,
        builder: (ctx) => _StickerPickerSheet(
          tokens: tok,
          onPick: (emoji) => onAction?.call('__guestbook_sign__', {
            'collection': collection,
            'text': emoji,
          }),
        ),
      );
    }

    // Tapping a sticker you can manage (any sticker if you're the owner, your
    // own otherwise) opens a small sheet: the owner sees who left it, and
    // either party can remove it. Server-enforced — the client only offers it.
    void openStickerSheet(Map r) {
      final emoji = (r['text'] ?? '⭐').toString();
      final id = (r['id'] ?? '').toString();
      final name = (r['name'] ?? '').toString();
      final canRemove = isOwner || r['mine'] == true;
      final who = r['mine'] == true
          ? 'Your sticker'
          : (name.isEmpty ? 'Left by a guest' : 'Left by $name');
      showAdaptiveSheet<void>(
        context: context,
        useRootNavigator: _ModalScope.useRootNavigator(context),
        showDragHandle: true,
        maxWidth: 360,
        builder: (ctx) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(emoji, style: const TextStyle(fontSize: 30)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        who,
                        style: tok.bodyStyle(
                          'lg',
                          weight: 'semibold',
                          color: tok.text,
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: tok.space('normal')),
                if (canRemove)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: (id.isEmpty || onAction == null)
                        ? null
                        : () {
                            Navigator.of(ctx).pop();
                            onAction?.call('__sticker_remove__', {
                              'collection': collection,
                              'id': id,
                            });
                          },
                    icon: Icon(
                      Icons.delete_outline,
                      color: tok.toneText('danger'),
                    ),
                    label: Text(
                      'Remove sticker',
                      style: TextStyle(color: tok.toneText('danger')),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // A host can manage any sticker; a placer only their own ("mine" is the
    // server's per-viewer flag). Anyone may tap one whose name reached them,
    // to see who left it.
    bool canManage(Map r) => isOwner || r['mine'] == true || '${r['name'] ?? ''}'.isNotEmpty;

    Widget wall = preset == 'grid'
        // TIDY ROWS: the stickers in order, each upright.
        ? Padding(
            padding: tok.pad('snug'),
            child: Wrap(
              spacing: tok.space('tight'),
              runSpacing: tok.space('tight'),
              children: [
                for (final r in shown)
                  GestureDetector(
                    onTap: canManage(r) ? () => openStickerSheet(r) : null,
                    behavior: HitTestBehavior.opaque,
                    child: Text((r['text'] ?? '⭐').toString(), style: TextStyle(fontSize: stickerSize)),
                  ),
              ],
            ),
          )
        : LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth.isFinite ? constraints.maxWidth : 320.0;
        final h = (120 + shown.length * 3.5).clamp(120.0, 280.0);
        return SizedBox(
          width: w,
          height: h,
          child: Stack(
            children: [
              for (final r in shown)
                Builder(
                  builder: (context) {
                    final seed = (r['id'] ?? r['created_at'] ?? '').toString();
                    final hash = seed.hashCode;
                    final dx = (hash & 0xFFFF) / 0xFFFF * (w - stickerSize - 14);
                    final dy = ((hash >> 16) & 0xFFFF) / 0xFFFF * (h - stickerSize - 14);
                    final rot = (((hash >> 8) & 0xFF) / 255 - 0.5) * 0.6;
                    return Positioned(
                      left: dx,
                      top: dy,
                      child: Transform.rotate(
                        angle: rot,
                        child: GestureDetector(
                          onTap: canManage(r) ? () => openStickerSheet(r) : null,
                          behavior: HitTestBehavior.opaque,
                          child: Text(
                            (r['text'] ?? '⭐').toString(),
                            style: TextStyle(
                              fontSize: stickerSize,
                              shadows: [
                                Shadow(blurRadius: 4, color: Colors.black26),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        );
      },
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (shown.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: tok.space('normal')),
            child: Text(
              StateResolver.resolveString(node['empty'], state).isEmpty
                  ? 'No stickers yet – be the first.'
                  : StateResolver.resolveString(node['empty'], state),
              style: tok.bodyStyle('md', color: tok.textMuted),
            ),
          )
        else
          Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: band ? tok.toneSoft('accent') : tok.surfaceInset,
              borderRadius: BorderRadius.circular(tok.radiusFor('card')),
              border: band ? Border.all(color: tok.accent, width: 1.5) : null,
            ),
            child: wall,
          ),
        SizedBox(height: tok.space('snug')),
        Row(
          children: [
            FilledButton.tonalIcon(
              onPressed: onAction == null ? null : openPicker,
              icon: const Text('🫶', style: TextStyle(fontSize: 16)),
              label: const Text('Leave a sticker'),
            ),
            const Spacer(),
            if (rows.isNotEmpty)
              Text(
                '${rows.length} sticker${rows.length == 1 ? '' : 's'}',
                style: tok.bodyStyle('sm', color: tok.textMuted),
              ),
          ],
        ),
        // The promise, said where the guest acts – the server holds it.
        SizedBox(height: tok.space('xtight')),
        Text(
          identity == 'hosts'
              ? 'Only the hosts see who left each sticker.'
              : 'Your name shows with your sticker.',
          style: tok.bodyStyle('xs', color: tok.textFaint),
        ),
      ],
    );
  }

  // ==========================================================================
  // PHOTO APPROVAL — a picture the host has not let through yet.
  //
  // `$media.pending` is mounted by the host screen and is ONLY EVER NON-EMPTY
  // FOR A HOST: the server answers list_pending_memories for nobody else, and
  // the projection already withholds the rows themselves from everyone but the
  // author and the hosts. So a row's id being in that set is the entire
  // permission test the renderer needs, and there is deliberately no role
  // check here to drift away from the one on the server.
  //
  // GENERIC ON PURPOSE. The flagship photo wall renders its pictures as a List
  // of Image while the gathering templates use PhotoGallery — a marker that
  // only knew about one of them would miss the template the feature is named
  // after. This wraps a ROW, so it works wherever rows come from.
  //
  // APPROVING IS A SEPARATE, DELIBERATE TAP. The picture keeps its own gesture
  // (the lightbox, the row's own action); letting it through is its own
  // button. Publishing somebody's photograph to the whole guest list is not
  // something to do by brushing the screen.
  //
  // THREE STATES, Sep 16 2026 (the owner: "needs to be enabled"). `$media`
  // carries `pending` (nobody has decided), `hidden` (a host kept it hidden or
  // took it back) and `approved` (let through, gate on) — all host-only, all
  // from one read. Waiting gets "Show everyone" and "Keep hidden"; hidden gets
  // "Show everyone"; an approved photograph gets one QUIET corner control,
  // "Hide from everyone", because taking back is the rarer act and must not
  // sit on every picture as loudly as a decision that is actually owed.
  // Nothing here deletes — the gallery's own remove is a different control.
  // ==========================================================================
  Widget _pendingWrap(BuildContext context, Widget child, dynamic rowId) {
    final ref = '${rowId ?? ''}';
    if (ref.isEmpty) return child;

    Set<String> refsAt(String path) =>
        StateResolver.resolveList(path, state).map((e) => '$e').toSet();

    final hidden = refsAt(r'$media.hidden').contains(ref);
    final pending = !hidden && refsAt(r'$media.pending').contains(ref);

    if (!hidden && !pending) {
      if (onAction == null || !refsAt(r'$media.approved').contains(ref)) {
        return child;
      }
      return Stack(
        children: [
          child,
          Positioned(
            left: 4,
            top: 4,
            child: Tooltip(
              message: 'Hide from everyone',
              child: Material(
                color: Colors.black45,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () =>
                      onAction!('__hide_memory__', {'media_ref': ref}),
                  child: const Padding(
                    padding: EdgeInsets.all(5),
                    child: Icon(
                      Icons.visibility_off_outlined,
                      size: 14,
                      color: Colors.white,
                      semanticLabel: 'Hide from everyone',
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    final tok = t(context);

    Widget pill(String label, String action, {required bool main}) {
      return Material(
        color: main ? tok.accent : Colors.black.withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onAction == null
              ? null
              : () => onAction!(action, {'media_ref': ref}),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: main ? tok.onAccent : Colors.white,
              ),
            ),
          ),
        ),
      );
    }

    return Stack(
      children: [
        // Dimmed, not hidden: the host is looking AT the thing they are
        // deciding about.
        Opacity(opacity: 0.55, child: child),
        Positioned(
          left: 6,
          top: 6,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.62),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              // Never "declined": the host kept it back, and the person who
              // added it still has it.
              hidden ? 'Hidden' : 'Only you',
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
        ),
        Positioned(
          left: 6,
          right: 6,
          bottom: 6,
          // A Wrap, so the pair stacks on a narrow tile instead of
          // overflowing it — a gallery cell at three across is ~110 wide.
          child: Wrap(
            alignment: WrapAlignment.center,
            spacing: 4,
            runSpacing: 4,
            children: [
              pill('Show everyone', '__approve_memory__', main: true),
              if (pending) pill('Keep hidden', '__hide_memory__', main: false),
            ],
          ),
        ),
      ],
    );
  }

  Widget _photoGallery(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String?;
    final hasBind = bind != null && bind.isNotEmpty;
    final (readPath, writeKey) = hasBind ? _RenderNode._videoBindPaths(bind!) : ('', '');
    final raw = hasBind
        ? StateResolver.resolveList(readPath, state)
        : StateResolver.resolveList(node['data_source'], state);

    final urls = <String>[];
    // The row's own id, in lockstep with `urls` — an approval keys on it, and
    // a bare url list simply has none (those can never be pending, because
    // nothing could ever have approved them).
    final refs = <String>[];
    // UX-AUDIT-4 M6: what a screen reader says for each picture, in lockstep
    // too — the shared sentence when the row carries a date or a caption,
    // plain "Photo" for a bare url.
    final spoken = <String>[];
    for (final it in raw) {
      if (it is String && it.isNotEmpty) {
        urls.add(it);
        refs.add('');
        spoken.add('Photo');
      } else if (it is Map) {
        final u = (it['url'] ?? it['image'] ?? it['src'] ?? it['photo'] ?? '')
            .toString();
        if (u.isNotEmpty) {
          spoken.add(mediaSemanticLabel(it));
          urls.add(u);
          refs.add('${it['id'] ?? ''}');
        }
      }
    }

    // Owner curation is ORDINARY app use, not build tooling: adding/removing
    // photos must work in normal view mode (platform doctrine — user-facing
    // CRUD never hides behind Edit Mode). The write path is
    // __owner_field_update__, which the channel gates to the owner anyway,
    // so dropping the EditScope check loosens nothing server-side.
    final canEdit =
        hasBind && _hostViewer(state);
    final columns = _optInt(node['columns']) ?? (isWide(context) ? 4 : 3);
    final gap = tok.space('tight');

    void writeAll(List<String> next) {
      onAction?.call('__owner_field_update__', {
        'key': writeKey,
        'value': next,
      });
    }

    final pickPicture = PicturePickScope.of(context);
    Future<void> addPhoto() async {
      if (onPickFile == null && pickPicture == null) return;
      final url = pickPicture != null ? await pickPicture() : await onPickFile!('image');
      if (url == null || url.isEmpty) return;
      writeAll([...urls, url]);
    }

    // The whole gallery from the tapped photo on, swipe / click / arrow keys
    // to move through it (widgets/photo_pager.dart) — not one picture alone.
    void openLightbox(String url) {
      final index = urls.indexOf(url);
      showPhotoPager(
        context,
        urls: urls,
        initialIndex: index < 0 ? 0 : index,
        useRootNavigator: _ModalScope.useRootNavigator(context),
      );
    }

    if (urls.isEmpty && !canEdit) {
      final label = StateResolver.resolveString(node['placeholder'], state);
      if (label.isEmpty) return const SizedBox.shrink();
      return Container(
        padding: tok.pad('relaxed'),
        decoration: BoxDecoration(
          color: tok.surfaceInset,
          borderRadius: tok.brFor('card'),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.photo_library_outlined,
                size: 32,
                color: tok.textMuted,
              ),
              SizedBox(height: tok.space('tight')),
              Text(label, style: tok.bodyStyle('sm', color: tok.textMuted)),
            ],
          ),
        ),
      );
    }

    final tiles = <Widget>[];
    for (var i = 0; i < urls.length; i++) {
      final url = urls[i];
      Widget tile = Semantics(
        container: true,
        button: true,
        label: spoken[i],
        child: GestureDetector(
        onTap: () => openLightbox(url),
        child: ExcludeSemantics(
        child: ClipRRect(
          borderRadius: tok.brFor('card'),
          child: _netImage(
            url,
            fit: BoxFit.cover,
            placeholder: Container(color: tok.surfaceInset),
            error: Container(
              color: tok.surfaceInset,
              child: Icon(Icons.broken_image, size: 20, color: tok.textMuted),
            ),
          ),
        ),
        ),
        ),
      );
      if (canEdit) {
        tile = Stack(
          fit: StackFit.expand,
          children: [
            tile,
            Positioned(
              top: 4,
              right: 4,
              child: Material(
                color: Colors.black45,
                shape: const CircleBorder(),
                child: Semantics(
                  button: true,
                  label: 'Remove this photo',
                  child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => writeAll([...urls]..removeAt(i)),
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(Icons.close, size: 14, color: Colors.white),
                  ),
                ),
                ),
              ),
            ),
          ],
        );
      }
      tiles.add(_pendingWrap(context, tile, refs[i]));
    }
    if (canEdit) {
      tiles.add(
        GestureDetector(
          onTap: addPhoto,
          child: Container(
            decoration: BoxDecoration(
              color: tok.surfaceInset,
              borderRadius: tok.brFor('card'),
              border: Border.all(color: tok.border),
            ),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.add_a_photo_outlined, size: 22, color: tok.accentInk),
                  SizedBox(height: tok.space('xtight')),
                  Text(
                    'Add photo',
                    style: tok.bodyStyle('xs', color: tok.textMuted),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return GridView.count(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      crossAxisCount: columns.clamp(1, 6).toInt(),
      mainAxisSpacing: gap,
      crossAxisSpacing: gap,
      children: tiles,
    );
  }

  // ==========================================================================
  // THE PLATFORM'S LEAVE-BEHIND HOME (FACTS-HANDOFF §1)
  // ==========================================================================
  // `$memories` is mounted per viewer beside `$rsvp` — the rows are not page
  // state, because the approval gate is a per-viewer question. `{on: false}`
  // whenever the page declares its own `memories` pointer (its gallery is the
  // home), whenever the archetype says this occasion leaves nothing behind,
  // whenever the host turned the drop off, and before the day of the event.

  /// The drop's payload when this event has one, else null.
  Map<String, dynamic>? _platformMemories() {
    final raw = state[r'$memories'];
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    return m['on'] == true ? m : null;
  }

  /// COMPONENT-CONTRACT-PLAN §5 – THE DROP AS A BLOCK. The page places it and
  /// picks its look; everything inside is the platform's, exactly as the drop
  /// the renderer used to append. Off (before the day, turned off by the
  /// host, or a page whose own gallery is the home) it is not there for a
  /// guest, and the host in edit mode sees where it will be.
  Widget _photoDropBlock(BuildContext context) {
    final data = _platformMemories();
    if (data == null && !EditScope.of(context)) return const SizedBox.shrink();
    final tok = t(context);
    final header = _partSlotBlocks(tok, _partSlot(context, 'header', 0));
    final footer = _partSlotBlocks(tok, _partSlot(context, 'footer', 200));
    if (data != null) {
      return _memoryDrop(context, look: partPreset(node), header: header, footer: footer);
    }

    return Container(
      width: double.infinity,
      padding: tok.pad('normal'),
      decoration: BoxDecoration(
        color: tok.surface,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...header,
          Row(
            children: [
              Icon(Icons.add_photo_alternate_outlined, size: 20, color: tok.textMuted),
              SizedBox(width: tok.space('snug')),
              Expanded(
                child: Text(
                  'Photo drop – guests add their photos here from the day itself.',
                  style: tok.bodyStyle('sm', color: tok.textMuted),
                ),
              ),
            ],
          ),
          ...footer,
        ],
      ),
    );
  }

  Widget _memoryDrop(BuildContext context, {String look = 'sheet', List<Widget> header = const [], List<Widget> footer = const []}) {
    final data = _platformMemories();
    if (data == null) return const SizedBox.shrink();
    return MemoryDrop(
      header: header,
      footer: footer,
      data: data,
      look: look,
      tokens: t(context),
      onAdd: () => onAction?.call('__memory_add__', const <String, dynamic>{}),
      onRemove: (id) => onAction?.call('__memory_remove__', {'id': id}),
      onApprove: (id) => onAction?.call('__approve_memory__', {'media_ref': id}),
      onHide: (id) => onAction?.call('__hide_memory__', {'media_ref': id}),
      // The viewer (heart, cover, save) needs the event's channel, which the
      // screen holds — so these are intents, like add and remove.
      onOpen: (index) => onAction?.call('__memory_open__', {'index': index}),
      onSaveAll: () => onAction?.call('__memory_save_all__', const <String, dynamic>{}),
      // Whoever added a photo: their card, through the same intent a name in
      // a guest list opens.
      onPerson: (key) => onAction?.call('__person_card__', {'member_key': key}),
    );
  }

  // ==========================================================================
  // QABOX — "ask me anything", in ONE node.
  //   {"type":"QABox","collection":"questions","title":"Ask me anything",
  //    "placeholder":"What do you want to know?","empty":{...}}
  // Visitors ask via the channel's rate-guarded qa_submit (identity stamped,
  // collection allowlisted server-side); questions land PENDING and only
  // show publicly once the owner answers. The owner sees a moderation queue
  // inline — answer (multi-field owner_collection_op update) or dismiss
  // (delete). The AST wires zero actions.
  // ==========================================================================
  Widget _qaBox(BuildContext context) {
    final tok = t(context);
    final collection = (node['collection'] ?? 'questions').toString();
    final ds = node['data_source'] ?? '\$state.$collection';
    final rows = StateResolver.resolveList(ds, state)
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final isOwner = _hostViewer(state);
    // WHO SEES WHO ASKED is the box's `identity` (anonymous | hosts |
    // everyone, default hosts). The server stamps it on each question and
    // strips `name` wherever it does not allow (Autogenesis.GuestNames), so
    // this only chooses the words.
    final identity = switch (node['identity']?.toString()) {
      'anonymous' => 'anonymous',
      'everyone' => 'everyone',
      _ => 'hosts',
    };
    String askedBy(Map r) {
      final name = '${r['name'] ?? ''}'.trim();
      if (name.isNotEmpty) return 'Asked by $name';
      final promise = '${r['identity'] ?? ''}';
      return (promise.isEmpty || promise == 'anonymous')
          ? 'Asked anonymously'
          : 'Asked by a guest';
    }

    bool answeredRow(Map r) =>
        r['answered'] == true || '${r['answer'] ?? ''}'.trim().isNotEmpty;
    final answered = rows.where(answeredRow).toList()
      ..sort(
        (a, b) =>
            '${b['answered_at'] ?? b['created_at'] ?? ''}'.compareTo(
                '${a['answered_at'] ?? a['created_at'] ?? ''}'),
      );
    final pending = rows.where((r) => !answeredRow(r)).toList()
      ..sort(
        (a, b) => '${a['created_at'] ?? ''}'.compareTo(
            '${b['created_at'] ?? ''}'),
      );

    final title = StateResolver.resolveString(node['title'], state);
    final placeholder = StateResolver.resolveString(node['placeholder'], state);
    // COMPONENT-CONTRACT-PLAN §5: the box's look – open (the default), card
    // (the whole box in one card) or list (answered questions as a plain
    // list). Asking, answering and moderating are the same in every look.
    final preset = partPreset(node);

    final composerKey = '$path#qaq';
    final draft = ephemeral.get<String>(composerKey, '');
    final answerOpenKey = '$path#qaans';
    final answeringId = ephemeral.get<String>(answerOpenKey, '');

    void submit() {
      final q = draft.trim();
      if (q.isEmpty) return;
      onAction?.call('__qa_submit__', {
        'collection': collection,
        'question': q,
      });
      ephemeral.clearPrefix(composerKey);
    }

    Widget qaCard(Map r) => Container(
          width: double.infinity,
          padding: tok.pad('normal'),
          decoration: BoxDecoration(
            color: tok.surface,
            borderRadius: tok.brFor('card'),
            border: Border.all(color: tok.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Q', style: tok.statValueStyle(size: 18, color: tok.accentInk)),
                  SizedBox(width: tok.space('snug')),
                  Expanded(
                    child: Text(
                      '${r['question'] ?? ''}',
                      style: tok.bodyStyle('md', weight: 'semibold'),
                    ),
                  ),
                  if (isOwner)
                    IconButton(
                      icon: const Icon(Icons.close, size: 14),
                      tooltip: 'Remove',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => onAction?.call('__owner_collection_op__', {
                        'op': 'delete',
                        'collection': collection,
                        'id': r['id'],
                      }),
                    ),
                ],
              ),
              SizedBox(height: tok.space('tight')),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('A',
                      style: tok.statValueStyle(
                          size: 18, color: tok.accentSecondary)),
                  SizedBox(width: tok.space('snug')),
                  Expanded(
                    child: Text(
                      '${r['answer'] ?? ''}',
                      style: tok.bodyStyle('md'),
                    ),
                  ),
                ],
              ),
              SizedBox(height: tok.space('xtight')),
              Text(
                '${askedBy(r)} · '
                '${Formatters.apply(r['answered_at'] ?? r['created_at'], 'relative')}'
                '${r['mine'] == true ? ' · you asked this' : ''}',
                style: tok.bodyStyle('xs', color: tok.textFaint),
              ),
            ],
          ),
        );

    // THE LIST LOOK: the question in bold, the answer under it, no card.
    Widget listRow(Map r) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: Text('${r['question'] ?? ''}', style: tok.bodyStyle('md', weight: 'semibold'))),
                if (isOwner)
                  IconButton(
                    icon: const Icon(Icons.close, size: 14),
                    tooltip: 'Remove',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => onAction?.call('__owner_collection_op__', {
                      'op': 'delete',
                      'collection': collection,
                      'id': r['id'],
                    }),
                  ),
              ],
            ),
            SizedBox(height: tok.space('xtight')),
            Text('${r['answer'] ?? ''}', style: tok.bodyStyle('md')),
            SizedBox(height: tok.space('xtight')),
            Text(
              '${askedBy(r)} · '
              '${Formatters.apply(r['answered_at'] ?? r['created_at'], 'relative')}'
              '${r['mine'] == true ? ' · you asked this' : ''}',
              style: tok.bodyStyle('xs', color: tok.textFaint),
            ),
          ],
        );

    Widget pendingCard(Map r) {
      final id = '${r['id']}';
      final open = answeringId == id;
      final draftKey = '$path#qadraft/$id';
      final answerDraft = ephemeral.get<String>(draftKey, '');
      return Container(
        width: double.infinity,
        padding: tok.pad('normal'),
        decoration: BoxDecoration(
          color: tok.accentSoft,
          borderRadius: tok.brFor('card'),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${r['question'] ?? ''}',
                style: tok.bodyStyle('md', weight: 'semibold')),
            SizedBox(height: tok.space('xtight')),
            Text(
              '${askedBy(r)} · '
              '${Formatters.apply(r['created_at'], 'relative')} · only hosts see this',
              style: tok.bodyStyle('xs', color: tok.textMuted),
            ),
            SizedBox(height: tok.space('snug')),
            if (open) ...[
              _BoundTextField(
                syncedValue: answerDraft,
                onChanged: (v) => ephemeral.set(draftKey, v),
                decoration: Variants.inputDecoration(
                  tok,
                  placeholder: 'Write your answer…',
                ),
                style: tok.bodyStyle('md'),
                keyboardType: TextInputType.multiline,
                minLines: 2,
                maxLines: 4,
              ),
              SizedBox(height: tok.space('tight')),
            ],
            Row(
              children: [
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: tok.accent,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () {
                    if (!open) {
                      ephemeral.set(answerOpenKey, id);
                      return;
                    }
                    final a = answerDraft.trim();
                    if (a.isEmpty) return;
                    onAction?.call('__owner_collection_op__', {
                      'op': 'update',
                      'collection': collection,
                      'id': r['id'],
                      'patch': {
                        'answer': a,
                        'answered': true,
                        'answered_at':
                            DateTime.now().toUtc().toIso8601String(),
                      },
                    });
                    ephemeral.clearPrefix(draftKey);
                    ephemeral.set(answerOpenKey, '');
                  },
                  child: Text(open ? 'Post answer' : 'Answer'),
                ),
                SizedBox(width: tok.space('tight')),
                TextButton(
                  onPressed: () => onAction?.call('__owner_collection_op__', {
                    'op': 'delete',
                    'collection': collection,
                    'id': r['id'],
                  }),
                  child: const Text('Dismiss'),
                ),
              ],
            ),
          ],
        ),
      );
    }

    final box = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title.isNotEmpty) ...[
          _partTitle(context, 'title', title, tok.headingStyle('h3')) ?? Text(title, style: tok.headingStyle('h3')),
          SizedBox(height: tok.space('snug')),
        ],
        // Composer — everyone (auth enforced server-side; a signed-out tap
        // gets the channel's clear error toast).
        Row(
          children: [
            Expanded(
              child: _BoundTextField(
                syncedValue: draft,
                onChanged: (v) => ephemeral.set(composerKey, v),
                decoration: Variants.inputDecoration(
                  tok,
                  placeholder: placeholder.isEmpty
                      ? 'Ask me anything…'
                      : placeholder,
                ),
                style: tok.bodyStyle('md'),
                keyboardType: TextInputType.text,
                minLines: 1,
                maxLines: 2,
              ),
            ),
            SizedBox(width: tok.space('tight')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: tok.accent),
              onPressed: draft.trim().isEmpty ? null : submit,
              child: const Text('Ask'),
            ),
          ],
        ),
        SizedBox(height: tok.space('xtight')),
        Text(
          switch (identity) {
            'anonymous' =>
              'Questions are anonymous – not even the host sees who asked.',
            'everyone' => 'Your name shows with your question.',
            _ => 'Only the hosts see who asked.',
          },
          style: tok.bodyStyle('xs', color: tok.textFaint),
        ),
        // CRUD-PLAN §4C: the asker's own unanswered questions, so they can
        // see theirs landed and withdraw one. Rows carry only a server-set
        // "mine" flag — anonymity holds for everyone else.
        if (!isOwner && pending.any((r) => r['mine'] == true)) ...[
          SizedBox(height: tok.space('normal')),
          Text(
            'Waiting for an answer',
            style: tok.bodyStyle('sm', weight: 'semibold', color: tok.textMuted),
          ),
          SizedBox(height: tok.space('tight')),
          for (final r in pending.where((r) => r['mine'] == true)) ...[
            Container(
              width: double.infinity,
              padding: tok.pad('normal'),
              decoration: BoxDecoration(
                color: tok.surface,
                borderRadius: tok.brFor('card'),
                border: Border.all(color: tok.hairline),
              ),
              child: Row(
                children: [
                  Expanded(child: Text('${r['question'] ?? ''}', style: tok.bodyStyle('md'))),
                  TextButton(
                    onPressed: () => onAction?.call('__sticker_remove__', {
                      'collection': collection,
                      'id': '${r['id']}',
                    }),
                    child: const Text('Withdraw'),
                  ),
                ],
              ),
            ),
            SizedBox(height: tok.space('tight')),
          ],
        ],
        // Host moderation queue.
        if (isOwner && pending.isNotEmpty) ...[
          SizedBox(height: tok.space('normal')),
          Text(
            '${pending.length} waiting for you',
            style: tok.bodyStyle('sm',
                weight: 'semibold', color: tok.textMuted),
          ),
          SizedBox(height: tok.space('tight')),
          for (final r in pending) ...[
            pendingCard(r),
            SizedBox(height: tok.space('tight')),
          ],
        ],
        // Public feed: answered only.
        if (answered.isNotEmpty) ...[
          SizedBox(height: tok.space('normal')),
          if (preset == 'list')
            for (var i = 0; i < answered.length; i++) ...[
              if (i > 0) Divider(height: tok.space('normal'), color: tok.hairline),
              listRow(answered[i]),
            ]
          else
            for (final r in answered) ...[
              qaCard(r),
              SizedBox(height: tok.space('tight')),
            ],
        ] else if (!isOwner || pending.isEmpty) ...[
          SizedBox(height: tok.space('normal')),
          _inlineEmpty(context, node['empty']) ??
              Text(
                'No questions answered yet – be the first to ask.',
                style: tok.bodyStyle('sm', color: tok.textMuted),
              ),
        ],
      ],
    );
    if (preset != 'card') return box;
    return Container(
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.surface,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.border),
      ),
      child: box,
    );
  }

  Widget _collage(BuildContext context) {
    final tok = t(context);
    final bind = node['bind'] as String?;
    if (bind == null || bind.isEmpty) return const SizedBox.shrink();
    final (readPath, writeKey) = _RenderNode._videoBindPaths(bind);
    final items = StateResolver.resolveList(readPath, state)
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final isOwner =
        _hostViewer(state) &&
        onAction != null;
    final height = _optDouble(node['height']) ?? 320;
    final selKey = '$path#collagesel';
    final selected = ephemeral.get<String>(selKey, '');

    void writeAll(List<Map<String, dynamic>> next) {
      onAction?.call('__owner_field_update__', {
        'key': writeKey,
        'value': next,
      });
    }

    void patch(String id, Map<String, dynamic> changes) {
      writeAll([
        for (final it in items)
          if ('${it['id']}' == id) {...it, ...changes} else it,
      ]);
    }

    void addItem(String kind, String value) {
      // Land new items near the center with slight spread so stacked adds
      // don't hide behind each other.
      final n = items.length;
      writeAll([
        ...items,
        {
          'id': DateTime.now().microsecondsSinceEpoch.toString(),
          'kind': kind,
          'value': value,
          'x': 0.35 + (n % 4) * 0.08,
          'y': 0.30 + ((n ~/ 4) % 4) * 0.12,
          'size': kind == 'photo' ? 0.30 : 0.14,
          'rot': ((n * 7) % 21) - 10, // -10..10 degrees, deterministic
        },
      ]);
    }

    final pickPicture = PicturePickScope.of(context);
    Future<void> addPhoto() async {
      if (onPickFile == null && pickPicture == null) return;
      final url = pickPicture != null ? await pickPicture() : await onPickFile!('image');
      if (url == null || url.isEmpty) return;
      addItem('photo', url);
    }

    void openStickerPicker() {
      showAdaptiveSheet<void>(
        context: context,
        useRootNavigator: _ModalScope.useRootNavigator(context),
        showDragHandle: true,
        maxWidth: 420,
        builder: (ctx) => Padding(
          padding: tok.pad('relaxed'),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Add a sticker', style: tok.headingStyle('h3')),
              SizedBox(height: tok.space('snug')),
              Wrap(
                spacing: tok.space('tight'),
                runSpacing: tok.space('tight'),
                children: [
                  for (final e in kEventEmoji)
                    InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        addItem('emoji', e);
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Text(e, style: const TextStyle(fontSize: 26)),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    // Empty states.
    if (items.isEmpty && !isOwner) {
      final empty = StateResolver.resolveString(node['empty'], state);
      return empty.isEmpty
          ? const SizedBox.shrink()
          : Text(empty, style: tok.bodyStyle('md', color: tok.textMuted));
    }

    Widget itemWidget(Map<String, dynamic> it, double w, double h) {
      final id = '${it['id']}';
      final kind = '${it['kind']}';
      final size = ((it['size'] as num?)?.toDouble() ?? 0.15).clamp(0.05, 0.6);
      final rot = ((it['rot'] as num?)?.toDouble() ?? 0) * 3.14159 / 180.0;
      final px = w * size;
      final isSel = isOwner && selected == id;

      Widget body;
      if (kind == 'photo') {
        body = Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(4),
            boxShadow: tok.elevation(1),
          ),
          child: SizedBox(
            width: px,
            height: px,
            child: _netImage(
              '${it['value']}',
              fit: BoxFit.cover,
              placeholder: Container(color: tok.surfaceInset),
              error: Container(color: tok.surfaceInset),
            ),
          ),
        );
      } else {
        body = Text('${it['value']}', style: TextStyle(fontSize: px));
      }

      body = Transform.rotate(angle: rot, child: body);
      if (isSel) {
        body = Container(
          decoration: BoxDecoration(
            border: Border.all(color: tok.accent, width: 2),
            borderRadius: BorderRadius.circular(8),
          ),
          child: body,
        );
      }
      if (!isOwner) return body;

      return GestureDetector(
        onTap: () => ephemeral.set(selKey, isSel ? '' : id),
        onPanUpdate: (d) {
          // Live drag rides ephemeral so it's 60fps-local; the durable write
          // happens once on release.
          final dx = ephemeral.get<double>('$path#dx/$id', 0) + d.delta.dx;
          final dy = ephemeral.get<double>('$path#dy/$id', 0) + d.delta.dy;
          ephemeral.set('$path#dx/$id', dx);
          ephemeral.set('$path#dy/$id', dy);
        },
        onPanEnd: (_) {
          final dx = ephemeral.get<double>('$path#dx/$id', 0);
          final dy = ephemeral.get<double>('$path#dy/$id', 0);
          if (dx != 0 || dy != 0) {
            final nx = (((it['x'] as num?)?.toDouble() ?? 0.4) + dx / w)
                .clamp(0.0, 0.95);
            final ny = (((it['y'] as num?)?.toDouble() ?? 0.4) + dy / h)
                .clamp(0.0, 0.92);
            ephemeral.set('$path#dx/$id', 0.0);
            ephemeral.set('$path#dy/$id', 0.0);
            patch(id, {'x': nx, 'y': ny});
          }
        },
        child: body,
      );
    }

    final canvas = LayoutBuilder(
      builder: (context, cons) {
        final w = cons.maxWidth.isFinite ? cons.maxWidth : 360.0;
        final h = height;
        return SizedBox(
          width: w,
          height: h,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              if (items.isEmpty && isOwner)
                Center(
                  child: Text(
                    'Make it yours – add stickers and photos',
                    style: tok.bodyStyle('sm', color: tok.textFaint),
                  ),
                ),
              for (final it in items)
                Positioned(
                  left: w * (((it['x'] as num?)?.toDouble() ?? 0.4)) +
                      ephemeral.get<double>('$path#dx/${it['id']}', 0),
                  top: h * (((it['y'] as num?)?.toDouble() ?? 0.4)) +
                      ephemeral.get<double>('$path#dy/${it['id']}', 0),
                  child: itemWidget(it, w, h),
                ),
            ],
          ),
        );
      },
    );

    if (!isOwner) return canvas;

    Map<String, dynamic>? selItem() {
      for (final it in items) {
        if ('${it['id']}' == selected) return it;
      }
      return null;
    }

    Widget toolbarBtn(IconData icon, String tip, VoidCallback onTap) =>
        IconButton(
          icon: Icon(icon, size: 18),
          tooltip: tip,
          visualDensity: VisualDensity.compact,
          onPressed: onTap,
        );

    final sel = selItem();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: tok.hairline),
            borderRadius: tok.brFor('card'),
          ),
          child: ClipRRect(borderRadius: tok.brFor('card'), child: canvas),
        ),
        SizedBox(height: tok.space('tight')),
        // A WRAP, NOT A ROW. Two labelled chips plus up to four icon buttons
        // fit on one line at ordinary text sizes and do not at the largest
        // accessibility scale, where this overflowed by 93px — the owner's
        // toolbar is the one part of a Collage that has words in it, and words
        // are what grow. The platform never caps text scaling (RENDER-PLAN),
        // so the layout has to give instead. `Spacer` went with the Row: a
        // Wrap has no free space to push into, and the chips reading
        // left-to-right is the same order either way.
        Wrap(
          spacing: tok.space('tight'),
          runSpacing: tok.space('tight'),
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ActionChip(
              avatar: const Text('✨'),
              label: const Text('Sticker'),
              onPressed: openStickerPicker,
            ),
            ActionChip(
              avatar: Icon(Icons.add_a_photo_outlined,
                  size: 16, color: tok.accentInk),
              label: const Text('Photo'),
              onPressed: addPhoto,
            ),
            if (sel != null) ...[
              toolbarBtn(Icons.zoom_out, 'Smaller', () {
                final v = ((sel['size'] as num?)?.toDouble() ?? 0.15);
                patch(selected, {'size': (v * 0.85).clamp(0.05, 0.6)});
              }),
              toolbarBtn(Icons.zoom_in, 'Bigger', () {
                final v = ((sel['size'] as num?)?.toDouble() ?? 0.15);
                patch(selected, {'size': (v * 1.18).clamp(0.05, 0.6)});
              }),
              toolbarBtn(Icons.rotate_right, 'Rotate', () {
                final v = ((sel['rot'] as num?)?.toDouble() ?? 0);
                patch(selected, {'rot': (v + 15) % 360});
              }),
              toolbarBtn(Icons.delete_outline, 'Remove', () {
                ephemeral.set(selKey, '');
                writeAll(
                  [for (final it in items) if ('${it['id']}' != selected) it],
                );
              }),
            ],
          ],
        ),
      ],
    );
  }


  // AccountCard: the platform-owned "your account" summary for the Settings
  // screen. Replaces the byte-identical hand-written "Account — name, avatar &
  // units come from your profile" card that ~10 templates each copied. Shows the
  // owner's identity (name/avatar from the platform profile) + a one-line note
  // that identity/units/timezone are profile-owned, and a button that deep-links
  // to platform profile settings via the reserved __open_profile_settings__
  // intent. Author-overridable copy via "title"/"subtitle"/"action_label".
  Widget _accountCard(BuildContext context) {
    final tok = t(context);
    final name = StateResolver.resolveString(r'$profile.owner.name', state);
    final title = StateResolver.resolveString(node['title'], state);
    final subtitle = StateResolver.resolveString(node['subtitle'], state);
    final actionLabel =
        StateResolver.resolveString(node['action_label'], state);
    final heading = name.isNotEmpty
        ? name
        : (title.isNotEmpty ? title : 'Your account');
    final initial = heading.trim().isEmpty
        ? '?'
        : heading.trim().characters.first.toUpperCase();
    return Container(
      padding: tok.pad('relaxed'),
      decoration: Variants.cardDecoration(tok, 'surface', null),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: tok.surfaceInset,
                ),
                child: Text(
                  initial,
                  style: tok.bodyStyle(
                    'md',
                    weight: 'semibold',
                    color: tok.textMuted,
                  ),
                ),
              ),
              SizedBox(width: tok.space('snug')),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      heading,
                      style: tok.bodyStyle(
                        'md',
                        weight: 'semibold',
                        color: tok.textStrong,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle.isNotEmpty
                          ? subtitle
                          : 'Your name, photo, timezone and units come from your profile.',
                      style: tok.bodyStyle('sm', color: tok.textMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: tok.space('snug')),
          InkWell(
            borderRadius: tok.brFor('control'),
            onTap: () =>
                onAction?.call('__open_profile_settings__', const {}),
            child: Container(
              width: double.infinity,
              alignment: Alignment.center,
              padding: EdgeInsets.symmetric(vertical: tok.space('snug')),
              decoration: BoxDecoration(
                borderRadius: tok.brFor('control'),
                border: Border.all(color: tok.hairline),
              ),
              child: Text(
                actionLabel.isNotEmpty
                    ? actionLabel
                    : 'Manage profile & preferences',
                style: tok.bodyStyle(
                  'sm',
                  weight: 'semibold',
                  color: tok.accentInk,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// UX-AUDIT-3 M6: the standing-yes switch in the cadence's own word. Reads
/// the raw Cadence grammar ("weekly:thu") or its description ("Weekly · Thu").
String _everyLabel(String cadence) {
  final c = cadence.trim().toLowerCase();
  if (c.startsWith('daily')) return 'Every day';
  if (c.startsWith('biweekly')) return 'Every other week';
  if (c.startsWith('weekly')) return 'Every week';
  if (c.startsWith('monthly')) return 'Every month';
  if (c.startsWith('yearly')) return 'Every year';
  return 'Every time';
}

/// UX-AUDIT-7 M1: what it costs, said once, in the event's own currency.
///
/// The price is an ordinary details field a host can set from Settings at any
/// time — a week after the event was made, long after people answered — and
/// nothing on that path looks at the page. So it reached guests as a line in
/// the details and nowhere else, and the RSVP, which is where somebody
/// COMMITS, never mentioned money at all.
///
/// Empty for the events that declare no price, which is most of them.
String _costLine(Map<String, dynamic> state, [int teamSize = 0]) {
  final raw = StateResolver.resolveString(r'$context.event.cost', state).trim();
  if (raw.isEmpty) return '';

  final n = num.tryParse(raw);
  if (n == null || n <= 0) return '';

  // `apply` is Formatters', not StateResolver's — same file, different class.
  // TEAMS: the price is per person; a team pays for its size, said both ways
  // ("$10.00 per team · $5.00 each") so the sum is never a surprise.
  if (teamSize > 1) {
    return '${Formatters.apply(n * teamSize, 'currency')} per team · ${Formatters.apply(n, 'currency')} each';
  }
  return '${Formatters.apply(n, 'currency')} per person';
}

/// SETTINGS-PLAN §4 — CHIP-IN, as the RSVP draws it: on when the event says
/// so (`$context.event.payment`), pointed at the OWNER's own handles
/// (`$profile.owner`, the one place a payment handle is public), with the
/// cost when there is one. Null when it is off, when the host has nowhere to
/// send it, and when the event is called off – nobody pays for that (the
/// PayButton's rule, UX-AUDIT-9 H2).
_ChipIn? _chipIn(Map<String, dynamic> state) {
  if (StateResolver.resolveString(r'$context.event.payment', state) != 'chip_in') return null;
  if (_calledOffForViewer(state)) return null;
  final profile = state[r'$profile'];
  final owner = profile is Map ? profile['owner'] : null;
  final handles = <String, String>{
    for (final p in _ChipIn.providers.keys)
      if (owner is Map && '${owner[p] ?? ''}'.trim().isNotEmpty) p: '${owner[p]}'.trim(),
  };
  if (handles.isEmpty) return null;
  final n = num.tryParse(StateResolver.resolveString(r'$context.event.cost', state).trim());
  final amount = n != null && n > 0 ? n : null;
  return _ChipIn(
    handles: handles,
    amount: amount,
    amountText: amount == null ? '' : Formatters.apply(amount, 'currency'),
    required: StateResolver.resolveBool(r'$context.event.payment_required', state),
    note: StateResolver.resolveString(r'$context.event.title', state).trim(),
  );
}
