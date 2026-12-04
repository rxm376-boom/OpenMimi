part of '../ast_renderer.dart';

// Tic-tac-toe and connect four.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

extension _BoardGameBuilders on _RenderNode {

  // ==========================================================================
  // TICTACTOE / CONNECTFOUR — the first DUAL-MODE games. With no `bind` they
  // are renderer-owned like every other game in this section. WITH a `bind`,
  // the whole game map lives at the bound DURABLE key and the builder becomes
  // a VIEW + move-proposer over shared state — the Poll/Scoreboard shape:
  // read the map from the resolver, propose a full replacement via
  // __input_update__, let the platform broadcast it to every device. Trust
  // model is friends-not-adversaries: any client could write any map; nothing
  // here defends against a hostile peer, and that is a deliberate scope cut
  // (same as Poll), not an oversight.
  // ==========================================================================

  // Normalize a shared two-seat game map from the wire. Every field tolerates
  // null/junk (another client — or a template author — may have written
  // anything); the result always has the full shape. `winner` is '' while
  // in progress internally (null on the wire) so comparisons stay cheap.
  Map<String, dynamic> _twoSeatGame(dynamic raw, int cellCount) {
    final m = raw is Map ? raw : const {};
    var cells = m['cells'] is List
        ? [for (final c in (m['cells'] as List)) '$c']
        : <String>[];
    if (cells.length != cellCount) cells = List<String>.filled(cellCount, '');
    var winner = m['winner'] == null ? '' : '${m['winner']}';
    if (winner != 'X' && winner != 'O' && winner != 'draw') winner = '';
    return {
      'cells': cells,
      'turn': '${m['turn'] ?? 'X'}' == 'O' ? 'O' : 'X',
      'winner': winner,
      'x_id': '${m['x_id'] ?? ''}',
      'o_id': '${m['o_id'] ?? ''}',
      'moves': m['moves'] is num
          ? (m['moves'] as num).toInt()
          : cells.where((c) => c.isNotEmpty).length,
      'nonce': '${m['nonce'] ?? ''}',
    };
  }

  List<int>? _tttWinLine(List<String> c) {
    const lines = [
      [0, 1, 2], [3, 4, 5], [6, 7, 8], // rows
      [0, 3, 6], [1, 4, 7], [2, 5, 8], // columns
      [0, 4, 8], [2, 4, 6], // diagonals
    ];
    for (final l in lines) {
      final v = c[l[0]];
      if (v.isNotEmpty && v == c[l[1]] && v == c[l[2]]) return l;
    }
    return null;
  }

  Widget _ticTacToe(BuildContext context) {
    final tok = t(context);
    final editing = EditScope.of(context);
    final noAnim = editing || MediaQuery.of(context).disableAnimations;
    final xLabelRaw = StateResolver.resolveString(node['x_label'], state);
    final oLabelRaw = StateResolver.resolveString(node['o_label'], state);
    final xLabel = xLabelRaw.isEmpty ? 'X' : xLabelRaw;
    final oLabel = oLabelRaw.isEmpty ? 'O' : oLabelRaw;
    final actionId = node['action_id'] as String?;
    final bind = node['bind'] as String?;
    final normalizedBind = bind != null
        ? StateResolver.normalizeBind(bind)
        : null;
    final shared = normalizedBind != null;

    // Both modes normalize to the same locals so ONE render path serves both.
    List<String> cells;
    String turn;
    String winner; // '' while playing
    var xId = '';
    var oId = '';
    var mySeat = '';
    var caller = '';
    var nonce = '';
    var round = 0;
    if (shared) {
      final g = _twoSeatGame(StateResolver.resolve(bind, state), 9);
      cells = g['cells'] as List<String>;
      turn = g['turn'] as String;
      winner = g['winner'] as String;
      xId = g['x_id'] as String;
      oId = g['o_id'] as String;
      nonce = g['nonce'] as String;
      // caller_id may arrive as int or string depending on the host — compare
      // stringified, like ReactionBar does.
      caller = StateResolver.resolveString(r'$context.caller_id', state);
      if (caller.isNotEmpty) {
        if (caller == xId) mySeat = 'X';
        if (caller == oId) mySeat = 'O';
      }
    } else {
      round = ephemeral.get<int>('$path#ttt_round', 0);
      final stored = ephemeral.get<List<String>>(
        '$path#ttt_cells',
        const <String>[],
      );
      cells = stored.length == 9 ? stored : List<String>.filled(9, '');
      final placed = cells.where((c) => c.isNotEmpty).length;
      turn = placed.isEven ? 'X' : 'O'; // X always opens
      final line = _tttWinLine(cells);
      winner = line != null ? cells[line[0]] : (placed == 9 ? 'draw' : '');
    }
    final winLine = _tttWinLine(cells);
    final spectator =
        shared && xId.isNotEmpty && oId.isNotEmpty && mySeat.isEmpty;
    // Turn eligibility. An UNCLAIMED seat is playable by anyone qualified to
    // claim it: first mover takes X; the second DISTINCT caller takes O (the
    // X player can't hold both seats, so a solo owner waits for an opponent).
    // With no caller context at all, seats stay unclaimed forever and the
    // board degrades to pass-and-play over shared state — harmless.
    final canAct = !editing &&
        winner.isEmpty &&
        !spectator &&
        (!shared ||
            (turn == 'X'
                ? (xId.isEmpty || mySeat == 'X')
                : (oId.isEmpty
                    ? !(caller.isNotEmpty && caller == xId)
                    : mySeat == 'O')));

    void fireOnce(String res, String guardKey) {
      if (actionId == null) return;
      if (ephemeral.get<bool>(guardKey, false)) return;
      ephemeral.set(guardKey, true);
      onAction?.call(actionId, {'winner': res});
    }

    void play(int i) {
      if (editing || winner.isNotEmpty || cells[i].isNotEmpty || !canAct) {
        return;
      }
      final newCells = [...cells]..[i] = turn;
      final line = _tttWinLine(newCells);
      final res = line != null
          ? turn
          : (newCells.where((c) => c.isNotEmpty).length == 9 ? 'draw' : '');
      if (shared) {
        // SERVER-AUTHORITATIVE (events pivot): the host dispatches game_move;
        // the server applies seats/turns/rules and broadcasts the new board.
        // The mover's host fires the authored action with {winner} when the
        // reply says this move ended the game — so only one device fires.
        onAction?.call('__game_move__', {
          'bind': normalizedBind,
          'game': 'tictactoe',
          'move': {'type': 'move', 'index': i},
          if (actionId != null) 'action_id': actionId,
        });
      } else {
        ephemeral.set('$path#ttt_cells', newCells);
        if (res.isNotEmpty) fireOnce(res, '$path#ttt_fired_$round');
      }
    }

    void restart() {
      if (shared) {
        // Server-side rematch: seats released, fresh nonce — the engine
        // enforces that only a player (or an untouched board) may reset.
        onAction?.call('__game_move__', {
          'bind': normalizedBind,
          'game': 'tictactoe',
          'move': {'type': 'reset'},
        });
      } else {
        ephemeral.set('$path#ttt_round', round + 1);
        // Falls back to the fresh 9-cell board on the next build.
        ephemeral.set('$path#ttt_cells', const <String>[]);
      }
    }

    final canRestart = !editing &&
        (!shared || mySeat.isNotEmpty || (xId.isEmpty && oId.isEmpty));

    Widget cell(int i) {
      final v = cells[i];
      final inWin = winLine != null && winLine.contains(i);
      final markColor = v == 'X' ? tok.accentInk : tok.inkOrText(tok.accentSecondary);
      return AspectRatio(
        aspectRatio: 1,
        child: InkWell(
          onTap: (canAct && v.isEmpty) ? () => play(i) : null,
          borderRadius: tok.brFor('control'),
          child: AnimatedContainer(
            duration: noAnim
                ? Duration.zero
                : const Duration(milliseconds: 160),
            margin: EdgeInsets.all(tok.space('xtight') / 2),
            decoration: BoxDecoration(
              color: inWin ? tok.toneSoft('success') : tok.surface,
              border: Border.all(
                color: inWin ? tok.toneColor('success') : tok.hairline,
              ),
              borderRadius: tok.brFor('control'),
            ),
            alignment: Alignment.center,
            child: AnimatedSwitcher(
              duration: noAnim
                  ? Duration.zero
                  : const Duration(milliseconds: 160),
              transitionBuilder: (child, anim) =>
                  ScaleTransition(scale: anim, child: child),
              child: Text(
                v,
                key: ValueKey(v),
                style: tok.headingStyle('h2', color: markColor),
              ),
            ),
          ),
        ),
      );
    }

    Widget seatChip(String seat, String label) {
      final active = winner.isEmpty && turn == seat;
      final c = seat == 'X' ? tok.accentInk : tok.inkOrText(tok.accentSecondary);
      return Container(
        padding: tok.padSymmetric(v: 'tight', h: 'snug'),
        decoration: BoxDecoration(
          color: active ? tok.accentSoft : tok.surfaceAlt,
          border: Border.all(color: active ? c : tok.hairline),
          borderRadius: tok.brFor('pill'),
        ),
        child: Text(
          '$seat · $label${shared && mySeat == seat ? ' (you)' : ''}',
          style: tok.bodyStyle(
            'sm',
            weight: active ? 'bold' : 'semibold',
            color: active ? c : tok.textMuted,
          ),
        ),
      );
    }

    String status;
    if (winner == 'draw') {
      status = "It's a draw";
    } else if (winner == 'X') {
      status = '$xLabel wins!';
    } else if (winner == 'O') {
      status = '$oLabel wins!';
    } else {
      final tn = turn == 'X' ? xLabel : oLabel;
      status = shared && mySeat == turn ? 'Your move ($tn)' : '$tn to move';
    }
    String? hint;
    if (shared && winner.isEmpty) {
      if (xId.isEmpty) {
        hint = 'First move claims the $xLabel seat.';
      } else if (oId.isEmpty) {
        hint = mySeat == 'X'
            ? 'Waiting for an opponent to take $oLabel…'
            : 'Your first move claims the $oLabel seat.';
      } else if (spectator) {
        hint = 'Watching – both seats are taken.';
      }
    }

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
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                seatChip('X', xLabel),
                SizedBox(width: tok.space('tight')),
                seatChip('O', oLabel),
              ],
            ),
            _gameGhostButton(
              tok,
              icon: Icons.refresh,
              label: shared ? 'Rematch' : 'New Game',
              onTap: canRestart ? restart : null,
            ),
          ],
        ),
        SizedBox(height: tok.space('snug')),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: AspectRatio(
              aspectRatio: 1,
              child: Column(
                children: [
                  for (var r = 0; r < 3; r++)
                    Expanded(
                      child: Row(
                        children: [
                          for (var c = 0; c < 3; c++)
                            Expanded(child: cell(r * 3 + c)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        SizedBox(height: tok.space('tight')),
        Text(
          status,
          style: tok.bodyStyle(
            'md',
            weight: 'semibold',
            color: winner.isEmpty ? tok.text : tok.accentStrong,
          ),
        ),
        if (hint != null)
          Text(hint, style: tok.bodyStyle('sm', color: tok.textMuted)),
      ],
    );
  }

  // 4-in-a-row scan over the 7×6 board: every cell, four directions (→ ↓ ↘ ↙)
  // — that covers all lines exactly once without double bookkeeping.
  List<int>? _c4WinLine(List<String> c) {
    const w = 7, h = 6;
    const dirs = [
      [1, 0], [0, 1], [1, 1], [-1, 1], //
    ];
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final v = c[y * w + x];
        if (v.isEmpty) continue;
        for (final d in dirs) {
          final x3 = x + 3 * d[0], y3 = y + 3 * d[1];
          if (x3 < 0 || x3 >= w || y3 >= h) continue;
          final line = <int>[];
          var ok = true;
          for (var k = 0; k < 4; k++) {
            final idx = (y + k * d[1]) * w + (x + k * d[0]);
            line.add(idx);
            if (c[idx] != v) {
              ok = false;
              break;
            }
          }
          if (ok) return line;
        }
      }
    }
    return null;
  }

  // Same dual-mode contract as TicTacToe (see the block header above); only
  // the board (7×6, gravity) and the win scan differ. X discs take tok.accent,
  // O discs tok.accentSecondary — token-derived, never literal red/yellow.
  Widget _connectFour(BuildContext context) {
    final tok = t(context);
    final editing = EditScope.of(context);
    final noAnim = editing || MediaQuery.of(context).disableAnimations;
    final xLabelRaw = StateResolver.resolveString(node['x_label'], state);
    final oLabelRaw = StateResolver.resolveString(node['o_label'], state);
    final xLabel = xLabelRaw.isEmpty ? 'Player 1' : xLabelRaw;
    final oLabel = oLabelRaw.isEmpty ? 'Player 2' : oLabelRaw;
    final actionId = node['action_id'] as String?;
    final bind = node['bind'] as String?;
    final normalizedBind = bind != null
        ? StateResolver.normalizeBind(bind)
        : null;
    final shared = normalizedBind != null;

    List<String> cells;
    String turn;
    String winner;
    var xId = '';
    var oId = '';
    var mySeat = '';
    var caller = '';
    var nonce = '';
    var round = 0;
    if (shared) {
      final g = _twoSeatGame(StateResolver.resolve(bind, state), 42);
      cells = g['cells'] as List<String>;
      turn = g['turn'] as String;
      winner = g['winner'] as String;
      xId = g['x_id'] as String;
      oId = g['o_id'] as String;
      nonce = g['nonce'] as String;
      caller = StateResolver.resolveString(r'$context.caller_id', state);
      if (caller.isNotEmpty) {
        if (caller == xId) mySeat = 'X';
        if (caller == oId) mySeat = 'O';
      }
    } else {
      round = ephemeral.get<int>('$path#c4_round', 0);
      final stored = ephemeral.get<List<String>>(
        '$path#c4_cells',
        const <String>[],
      );
      cells = stored.length == 42 ? stored : List<String>.filled(42, '');
      final placed = cells.where((c) => c.isNotEmpty).length;
      turn = placed.isEven ? 'X' : 'O';
      final line = _c4WinLine(cells);
      winner = line != null ? cells[line[0]] : (placed == 42 ? 'draw' : '');
    }
    final winLine = _c4WinLine(cells);
    final spectator =
        shared && xId.isNotEmpty && oId.isNotEmpty && mySeat.isEmpty;
    // Seat/turn gating — identical rule to TicTacToe (see the comment there).
    final canAct = !editing &&
        winner.isEmpty &&
        !spectator &&
        (!shared ||
            (turn == 'X'
                ? (xId.isEmpty || mySeat == 'X')
                : (oId.isEmpty
                    ? !(caller.isNotEmpty && caller == xId)
                    : mySeat == 'O')));
    // Tag for the fall-animation keys: a new round/nonce re-keys every disc,
    // so a rematch replays drops while ordinary rebuilds never do.
    final roundTag = shared ? nonce : '$round';

    int dropRow(int col) {
      for (var r = 5; r >= 0; r--) {
        if (cells[r * 7 + col].isEmpty) return r;
      }
      return -1;
    }

    void fireOnce(String res, String guardKey) {
      if (actionId == null) return;
      if (ephemeral.get<bool>(guardKey, false)) return;
      ephemeral.set(guardKey, true);
      onAction?.call(actionId, {'winner': res});
    }

    void play(int col) {
      if (!canAct) return;
      final r = dropRow(col);
      if (r < 0) return; // full column
      final i = r * 7 + col;
      final newCells = [...cells]..[i] = turn;
      final line = _c4WinLine(newCells);
      final res = line != null
          ? turn
          : (newCells.where((c) => c.isNotEmpty).length == 42 ? 'draw' : '');
      if (shared) {
        // Server-authoritative, like TicTacToe: the engine applies gravity,
        // turns, and win detection; the mover's host fires the authored
        // action off the reply's winner.
        onAction?.call('__game_move__', {
          'bind': normalizedBind,
          'game': 'connect_four',
          'move': {'type': 'move', 'col': col},
          if (actionId != null) 'action_id': actionId,
        });
      } else {
        ephemeral.set('$path#c4_cells', newCells);
        if (res.isNotEmpty) fireOnce(res, '$path#c4_fired_$round');
      }
    }

    void restart() {
      if (shared) {
        onAction?.call('__game_move__', {
          'bind': normalizedBind,
          'game': 'connect_four',
          'move': {'type': 'reset'},
        });
      } else {
        ephemeral.set('$path#c4_round', round + 1);
        ephemeral.set('$path#c4_cells', const <String>[]);
      }
    }

    final canRestart = !editing &&
        (!shared || mySeat.isNotEmpty || (xId.isEmpty && oId.isEmpty));

    Widget hole(int i) {
      final v = cells[i];
      final inWin = winLine != null && winLine.contains(i);
      final r = i ~/ 7;
      Widget disc = const SizedBox.expand();
      if (v.isNotEmpty) {
        final dc = v == 'X' ? tok.accent : tok.accentSecondary;
        final ball = Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: dc,
            border: inWin
                ? Border.all(color: tok.toneColor('success'), width: 3)
                : null,
          ),
        );
        disc = noAnim
            ? ball
            : TweenAnimationBuilder<double>(
                // Keyed per (round, cell): the fall plays once when the disc
                // first appears and never replays on unrelated rebuilds.
                key: ValueKey('c4d-$roundTag-$i'),
                tween: Tween(begin: -(r + 1.0), end: 0),
                duration: Duration(milliseconds: 120 + 40 * r),
                curve: Curves.easeIn,
                builder: (ctx, dy, child) => FractionalTranslation(
                  translation: Offset(0, dy),
                  child: child,
                ),
                child: ball,
              );
      }
      return Expanded(
        child: AspectRatio(
          aspectRatio: 1,
          child: Padding(
            padding: const EdgeInsets.all(3),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: tok.surfaceInset,
                  ),
                ),
                disc,
              ],
            ),
          ),
        ),
      );
    }

    final board = AspectRatio(
      aspectRatio: 7 / 6,
      child: Container(
        padding: EdgeInsets.all(tok.space('xtight')),
        decoration: BoxDecoration(
          color: tok.surfaceAlt,
          borderRadius: tok.brFor('card'),
          border: Border.all(color: tok.hairline),
        ),
        // Falling discs translate in from above their hole; clipping at the
        // FRAME (not per hole) keeps the fall visible across the board while
        // never painting outside it.
        child: ClipRRect(
          borderRadius: tok.brFor('card'),
          child: Row(
            children: [
              for (var cIdx = 0; cIdx < 7; cIdx++)
                Expanded(
                  child: InkWell(
                    onTap: (canAct && dropRow(cIdx) >= 0)
                        ? () => play(cIdx)
                        : null,
                    child: Column(
                      children: [
                        for (var r = 0; r < 6; r++) hole(r * 7 + cIdx),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    Widget seatChip(String seat, String label) {
      final active = winner.isEmpty && turn == seat;
      final c = seat == 'X' ? tok.accent : tok.accentSecondary;
      return Container(
        padding: tok.padSymmetric(v: 'tight', h: 'snug'),
        decoration: BoxDecoration(
          color: active ? tok.accentSoft : tok.surfaceAlt,
          border: Border.all(color: active ? c : tok.hairline),
          borderRadius: tok.brFor('pill'),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(shape: BoxShape.circle, color: c),
            ),
            SizedBox(width: tok.space('xtight')),
            Text(
              '$label${shared && mySeat == seat ? ' (you)' : ''}',
              style: tok.bodyStyle(
                'sm',
                weight: active ? 'bold' : 'semibold',
                color: active ? c : tok.textMuted,
              ),
            ),
          ],
        ),
      );
    }

    String status;
    if (winner == 'draw') {
      status = "It's a draw";
    } else if (winner == 'X') {
      status = '$xLabel wins!';
    } else if (winner == 'O') {
      status = '$oLabel wins!';
    } else {
      final tn = turn == 'X' ? xLabel : oLabel;
      status = shared && mySeat == turn ? 'Your move ($tn)' : '$tn to move';
    }
    String? hint;
    if (shared && winner.isEmpty) {
      if (xId.isEmpty) {
        hint = 'First move claims the $xLabel seat.';
      } else if (oId.isEmpty) {
        hint = mySeat == 'X'
            ? 'Waiting for an opponent to take $oLabel…'
            : 'Your first move claims the $oLabel seat.';
      } else if (spectator) {
        hint = 'Watching – both seats are taken.';
      }
    }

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
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                seatChip('X', xLabel),
                SizedBox(width: tok.space('tight')),
                seatChip('O', oLabel),
              ],
            ),
            _gameGhostButton(
              tok,
              icon: Icons.refresh,
              label: shared ? 'Rematch' : 'New Game',
              onTap: canRestart ? restart : null,
            ),
          ],
        ),
        SizedBox(height: tok.space('snug')),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: board,
          ),
        ),
        SizedBox(height: tok.space('tight')),
        Text(
          status,
          style: tok.bodyStyle(
            'md',
            weight: 'semibold',
            color: winner.isEmpty ? tok.text : tok.accentStrong,
          ),
        ),
        if (hint != null)
          Text(hint, style: tok.bodyStyle('sm', color: tok.textMuted)),
      ],
    );
  }

  // Mine layout for Minesweeper: seeded shuffle over every cell EXCEPT the
  // first-revealed one. The layout doesn't exist until the first reveal and
  // its seed includes that index, so the opening tap can never be a mine —
  // lazily deriving the field IS the first-tap-safe implementation, no
  // mine-relocation dance needed.
  Set<int> _msMines(int total, int mines, int exclude, int seed) {
    final idx = [
      for (var i = 0; i < total; i++)
        if (i != exclude) i,
    ];
    idx.shuffle(math.Random(seed));
    return idx.take(mines).toSet();
  }

  int _msAdj(Set<int> minesSet, int i, int rows, int cols) {
    final r = i ~/ cols, c = i % cols;
    var n = 0;
    for (var dr = -1; dr <= 1; dr++) {
      for (var dc = -1; dc <= 1; dc++) {
        if (dr == 0 && dc == 0) continue;
        final rr = r + dr, cc = c + dc;
        if (rr < 0 || rr >= rows || cc < 0 || cc >= cols) continue;
        if (minesSet.contains(rr * cols + cc)) n++;
      }
    }
    return n;
  }

  // MINESWEEPER — local only. Contract: action_id fires once per round with
  // {won, seconds, mines}; bind mirrors `won`.
  Widget _minesweeper(BuildContext context) {
    final tok = t(context);
    final editing = EditScope.of(context);
    final rows = (_optInt(node['rows']) ?? 9).clamp(5, 12);
    final cols = (_optInt(node['cols']) ?? 9).clamp(5, 10);
    final total = rows * cols;
    // Density capped at a third of the board — beyond that the seeded layout
    // stops leaving a playable opening.
    final mines = (_optInt(node['mines']) ?? 10).clamp(1, total ~/ 3);
    final actionId = node['action_id'] as String?;
    final bind = node['bind'] as String?;
    final normalizedBind = bind != null
        ? StateResolver.normalizeBind(bind)
        : null;

    final round = ephemeral.get<int>('$path#ms_round', 0);
    final first = ephemeral.get<int>('$path#ms_first', -1);
    final revealed = ephemeral
        .get<List<int>>('$path#ms_rev', const <int>[])
        .toSet();
    final flags = ephemeral
        .get<List<int>>('$path#ms_flags', const <int>[])
        .toSet();
    final t0 = ephemeral.get<int>('$path#ms_t0', 0);
    final endMs = ephemeral.get<int>('$path#ms_end', 0);
    final lost = ephemeral.get<bool>('$path#ms_lost', false);

    final mineSet = first < 0
        ? const <int>{}
        : _msMines(total, mines, first, path.hashCode ^ round ^ first);
    final won =
        !lost && first >= 0 && revealed.length >= total - mineSet.length;
    final over = lost || won;

    void finish(bool didWin, int startMs) {
      if (ephemeral.get<bool>('$path#ms_fired', false)) return;
      ephemeral.set('$path#ms_fired', true);
      final now = DateTime.now().millisecondsSinceEpoch;
      ephemeral.set('$path#ms_end', now);
      final secs = startMs == 0 ? 0 : ((now - startMs) / 1000).round();
      if (normalizedBind != null) {
        onAction?.call('__input_update__', {
          'bind': normalizedBind,
          'value': didWin,
        });
      }
      if (actionId != null) {
        onAction?.call(actionId, {
          'won': didWin,
          'seconds': secs,
          'mines': mines,
        });
      }
    }

    void reveal(int i) {
      if (editing || over || flags.contains(i) || revealed.contains(i)) {
        return;
      }
      var f = first;
      var startMs = t0;
      if (f < 0) {
        // First reveal: fix the layout's identity and start the clock.
        f = i;
        startMs = DateTime.now().millisecondsSinceEpoch;
        ephemeral.set('$path#ms_first', f);
        ephemeral.set('$path#ms_t0', startMs);
      }
      final ms = _msMines(total, mines, f, path.hashCode ^ round ^ f);
      if (ms.contains(i)) {
        ephemeral.set('$path#ms_lost', true);
        finish(false, startMs);
        return;
      }
      // Iterative flood-fill from zero-adjacent cells. Flagged cells are
      // never auto-revealed — a flag is the player's claim, respect it.
      final newRev = {...revealed};
      final stack = <int>[i];
      while (stack.isNotEmpty) {
        final k = stack.removeLast();
        if (newRev.contains(k) || ms.contains(k) || flags.contains(k)) {
          continue;
        }
        newRev.add(k);
        if (_msAdj(ms, k, rows, cols) == 0) {
          final r = k ~/ cols, c = k % cols;
          for (var dr = -1; dr <= 1; dr++) {
            for (var dc = -1; dc <= 1; dc++) {
              final rr = r + dr, cc = c + dc;
              if (rr < 0 || rr >= rows || cc < 0 || cc >= cols) continue;
              final kk = rr * cols + cc;
              if (!newRev.contains(kk)) stack.add(kk);
            }
          }
        }
      }
      ephemeral.set('$path#ms_rev', newRev.toList());
      if (newRev.length >= total - ms.length) finish(true, startMs);
    }

    void toggleFlag(int i) {
      if (editing || over || revealed.contains(i)) return;
      final nf = {...flags};
      if (!nf.remove(i)) nf.add(i);
      ephemeral.set('$path#ms_flags', nf.toList());
    }

    void newGame() {
      ephemeral.set('$path#ms_round', round + 1);
      ephemeral.set('$path#ms_first', -1);
      ephemeral.set('$path#ms_rev', const <int>[]);
      ephemeral.set('$path#ms_flags', const <int>[]);
      ephemeral.set('$path#ms_t0', 0);
      ephemeral.set('$path#ms_end', 0);
      ephemeral.set('$path#ms_lost', false);
      ephemeral.set('$path#ms_fired', false);
    }

    // Number ramp from tones only — matches the classic 1=blue 2=green 3=red
    // feel without leaving the token system.
    Color numColor(int k) {
      switch (k) {
        case 1:
          return tok.toneColor('info');
        case 2:
          return tok.toneColor('success');
        case 3:
          return tok.toneColor('danger');
      }
      return tok.accentInk;
    }

    Widget cell(int i) {
      final isRev = revealed.contains(i);
      final isFlag = flags.contains(i);
      final showMine = lost && mineSet.contains(i);
      Widget child = const SizedBox.shrink();
      Color bgc = tok.surfaceAlt;
      if (isRev) {
        bgc = tok.surfaceInset;
        final k = _msAdj(mineSet, i, rows, cols);
        if (k > 0) {
          child = Text(
            '$k',
            style: tok.bodyStyle('md', weight: 'bold', color: numColor(k)),
          );
        }
      } else if (showMine) {
        bgc = tok.toneSoft('danger');
        child = const Text('💣', style: TextStyle(fontSize: 16));
      } else if (isFlag) {
        child = const Text('🚩', style: TextStyle(fontSize: 14));
      }
      return GestureDetector(
        onTap: editing ? null : () => reveal(i),
        onLongPress: editing ? null : () => toggleFlag(i),
        // Desktop parity: right-click flags, like every Minesweeper ever.
        onSecondaryTap: editing ? null : () => toggleFlag(i),
        child: Container(
          width: 36,
          height: 36,
          margin: const EdgeInsets.all(1),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bgc,
            border: Border.all(color: tok.hairline),
            borderRadius: tok.brFor('control'),
          ),
          child: child,
        ),
      );
    }

    Widget timeChip() {
      Widget make() {
        final now = DateTime.now().millisecondsSinceEpoch;
        final stop = endMs != 0 ? endMs : now;
        final secs = t0 == 0 ? 0 : ((stop - t0) / 1000).floor();
        return _gameStatChip(tok, 'Time', '${secs}s');
      }

      if (t0 == 0 || over) return make();
      // Live tick, Timer's StreamBuilder trick — only the chip rebuilds.
      return StreamBuilder(
        stream: Stream.periodic(const Duration(seconds: 1)),
        builder: (_, __) => make(),
      );
    }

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
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _gameStatChip(tok, 'Mines left', '${mines - flags.length}'),
                SizedBox(width: tok.space('tight')),
                timeChip(),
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
          // 36px touch targets are the floor; when 10 columns don't fit a
          // narrow phone, the board scrolls sideways instead of shrinking.
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var r = 0; r < rows; r++)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var c = 0; c < cols; c++) cell(r * cols + c),
                    ],
                  ),
              ],
            ),
          ),
        ),
        if (over) ...[
          SizedBox(height: tok.space('snug')),
          Container(
            width: double.infinity,
            padding: tok.pad('snug'),
            decoration: BoxDecoration(
              color: won ? tok.toneSoft('success') : tok.toneSoft('danger'),
              borderRadius: tok.brFor('control'),
            ),
            child: Text(
              won ? 'Cleared!' : 'Boom – that was a mine.',
              style: tok.bodyStyle(
                'md',
                weight: 'semibold',
                color: tok.toneInk(won ? 'success' : 'danger'),
              ),
            ),
          ),
        ],
        SizedBox(height: tok.space('xtight')),
        Text(
          'Long-press (or right-click) to flag.',
          style: tok.bodyStyle('sm', color: tok.textMuted),
        ),
      ],
    );
  }

  // Seeded deal for SlidingPuzzle, forced SOLVABLE. The classic parity rule:
  // count inversions over the non-blank tiles in reading order. Odd width —
  // solvable iff inversions are EVEN. Even width — solvable iff inversions +
  // the blank's row counted from the BOTTOM (1-based) is ODD (sanity check:
  // the solved board is 0 inversions with the blank on the bottom row = 1,
  // odd ✓). An unsolvable deal is fixed by swapping one adjacent non-blank
  // pair, which flips inversion parity by exactly one. That swap can (rarely)
  // reconstruct the solved board, and a shuffle can deal it outright — both
  // re-deal deterministically from the next sub-seed.
  List<int> _spInitTiles(int n, int seed) {
    final total = n * n;
    var attempt = 0;
    while (true) {
      final tiles = List<int>.generate(total, (i) => (i + 1) % total);
      tiles.shuffle(math.Random(seed + attempt));
      var inv = 0;
      for (var i = 0; i < total; i++) {
        if (tiles[i] == 0) continue;
        for (var j = i + 1; j < total; j++) {
          if (tiles[j] != 0 && tiles[j] < tiles[i]) inv++;
        }
      }
      final blankRowFromBottom = n - (tiles.indexOf(0) ~/ n);
      final solvable = n.isOdd
          ? inv.isEven
          : (inv + blankRowFromBottom).isOdd;
      if (!solvable) {
        for (var i = 0; i + 1 < total; i++) {
          if (tiles[i] != 0 && tiles[i + 1] != 0) {
            final tmp = tiles[i];
            tiles[i] = tiles[i + 1];
            tiles[i + 1] = tmp;
            break;
          }
        }
      }
      if (!_spSolved(tiles) || attempt >= 4) return tiles;
      attempt++;
    }
  }

  bool _spSolved(List<int> tiles) {
    for (var i = 0; i < tiles.length; i++) {
      if (tiles[i] != (i + 1) % tiles.length) return false;
    }
    return true;
  }

  // SLIDINGPUZZLE — the 15-puzzle, local only. Contract: action_id fires once
  // per round on solve with {moves, seconds}; bind mirrors the move count.
  Widget _slidingPuzzle(BuildContext context) {
    final tok = t(context);
    final editing = EditScope.of(context);
    final noAnim = editing || MediaQuery.of(context).disableAnimations;
    final n = (_optInt(node['size']) ?? 4).clamp(3, 5);
    final total = n * n;
    final actionId = node['action_id'] as String?;
    final bind = node['bind'] as String?;
    final normalizedBind = bind != null
        ? StateResolver.normalizeBind(bind)
        : null;

    final round = ephemeral.get<int>('$path#sp_round', 0);
    var tiles = ephemeral.get<List<int>>('$path#sp_tiles', const <int>[]);
    if (tiles.length != total) {
      // Fresh round (or a live `size` edit): derive the seeded deal.
      tiles = _spInitTiles(n, path.hashCode ^ round);
    }
    final movesN = ephemeral.get<int>('$path#sp_moves', 0);
    final t0 = ephemeral.get<int>('$path#sp_t0', 0);
    final endMs = ephemeral.get<int>('$path#sp_end', 0);
    final solved = _spSolved(tiles);

    void finish(int mv, int startMs) {
      if (ephemeral.get<bool>('$path#sp_fired', false)) return;
      ephemeral.set('$path#sp_fired', true);
      final now = DateTime.now().millisecondsSinceEpoch;
      ephemeral.set('$path#sp_end', now);
      if (actionId != null) {
        onAction?.call(actionId, {
          'moves': mv,
          'seconds': startMs == 0 ? 0 : ((now - startMs) / 1000).round(),
        });
      }
    }

    void tapTile(int j) {
      if (editing || solved || tiles[j] == 0) return;
      final b = tiles.indexOf(0);
      final rj = j ~/ n, cj = j % n, rb = b ~/ n, cb = b % n;
      // Row/column RUNS, not just the adjacent tile: tapping any tile in the
      // blank's row or column slides the whole run toward the gap — the
      // quality-of-life every good 15-puzzle ships (one tap instead of three).
      if (rj != rb && cj != cb) return;
      final step = rj == rb ? (cj > cb ? 1 : -1) : (rj > rb ? n : -n);
      final newTiles = List<int>.from(tiles);
      var cur = b;
      while (cur != j) {
        final next = cur + step;
        newTiles[cur] = newTiles[next];
        cur = next;
      }
      newTiles[j] = 0;
      // A run of k tiles counts as k moves, matching how solvers score.
      final mv = movesN + (rj == rb ? (cj - cb).abs() : (rj - rb).abs());
      var startMs = t0;
      if (startMs == 0) {
        startMs = DateTime.now().millisecondsSinceEpoch;
        ephemeral.set('$path#sp_t0', startMs);
      }
      ephemeral.set('$path#sp_tiles', newTiles);
      ephemeral.set('$path#sp_moves', mv);
      if (normalizedBind != null) {
        onAction?.call('__input_update__', {
          'bind': normalizedBind,
          'value': mv,
        });
      }
      if (_spSolved(newTiles)) finish(mv, startMs);
    }

    void newGame() {
      ephemeral.set('$path#sp_round', round + 1);
      // Falls back to the next round's seeded deal on the next build.
      ephemeral.set('$path#sp_tiles', null);
      ephemeral.set('$path#sp_moves', 0);
      ephemeral.set('$path#sp_t0', 0);
      ephemeral.set('$path#sp_end', 0);
      ephemeral.set('$path#sp_fired', false);
    }

    Widget tile(int i) {
      final v = tiles[i];
      if (v == 0) {
        return const SizedBox.expand();
      }
      return InkWell(
        onTap: (editing || solved) ? null : () => tapTile(i),
        borderRadius: tok.brFor('control'),
        child: AnimatedContainer(
          duration: noAnim ? Duration.zero : const Duration(milliseconds: 120),
          decoration: BoxDecoration(
            color: solved ? tok.accentSoft : tok.surface,
            border: Border.all(
              color: solved ? tok.accentStrong : tok.border,
            ),
            borderRadius: tok.brFor('control'),
          ),
          alignment: Alignment.center,
          child: FittedBox(
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Text(
                '$v',
                style: tok.headingStyle(
                  'h3',
                  color: solved ? tok.accentStrong : tok.text,
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget timeChip() {
      Widget make() {
        final now = DateTime.now().millisecondsSinceEpoch;
        final stop = endMs != 0 ? endMs : now;
        final secs = t0 == 0 ? 0 : ((stop - t0) / 1000).floor();
        return _gameStatChip(tok, 'Time', '${secs}s');
      }

      if (t0 == 0 || solved) return make();
      return StreamBuilder(
        stream: Stream.periodic(const Duration(seconds: 1)),
        builder: (_, __) => make(),
      );
    }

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
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _gameStatChip(tok, 'Moves', '$movesN'),
                SizedBox(width: tok.space('tight')),
                timeChip(),
              ],
            ),
            _gameGhostButton(
              tok,
              icon: Icons.refresh,
              label: 'Shuffle',
              onTap: editing ? null : newGame,
            ),
          ],
        ),
        SizedBox(height: tok.space('snug')),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 340),
            child: AspectRatio(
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
                                  padding: EdgeInsets.all(
                                    tok.space('xtight') / 2,
                                  ),
                                  child: tile(r * n + c),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (solved) ...[
          SizedBox(height: tok.space('snug')),
          Container(
            width: double.infinity,
            padding: tok.pad('snug'),
            decoration: BoxDecoration(
              color: tok.toneSoft('success'),
              borderRadius: tok.brFor('control'),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Solved in $movesN moves!',
                    style: tok.bodyStyle(
                      'md',
                      weight: 'semibold',
                      color: tok.toneInk('success'),
                    ),
                  ),
                ),
                _gameGhostButton(
                  tok,
                  icon: Icons.refresh,
                  label: 'Play again',
                  onTap: editing ? null : newGame,
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
