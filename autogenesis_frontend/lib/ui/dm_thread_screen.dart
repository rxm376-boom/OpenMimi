// lib/ui/dm_thread_screen.dart
//
// A 1:1 private message thread. Loads the conversation with one community
// member, sends new messages, and appends incoming ones live via the user
// channel's `new_dm` stream. Sends are gated server-side to community members.
//
// Presented as a REDUCED surface — a tall bottom sheet on a phone, a centered
// dialog on desktop — via `showDmThreadSheet`, so opening a DM overlays the
// app instead of taking over the whole screen. (A full-screen `DmThreadScreen`,
// never constructed, went: CLEANUP-PLAN §9 row 14.)

import 'dart:async';
import 'package:flutter/material.dart';

import '../adaptive_modal.dart';
import '../services/build_channel_service.dart' show BuildChannelService;
import '../services/user_channel_service.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/signature_text.dart';
import '../snackbar_ext.dart';
import '../services/funnel_client.dart';
import '../widgets/edit_message_dialog.dart';
import '../widgets/event_panel.dart' show EventPanelScope;
import '../widgets/house_palette.dart';

/// Open a DM thread as an adaptive sheet (bottom sheet on narrow, dialog on
/// wide) — the preferred, non-full-screen presentation.
///
/// Opened from inside an event (the People panel, a person card there) it
/// wears THAT event's colours, as everything inside an event does
/// (HOUSE-PALETTE-PLAN); from Community, the account's house look.
Future<void> showDmThreadSheet({
  required BuildContext context,
  required UserChannelService userChannelSvc,
  required int peerUserId,
  required String peerName,
  String? peerSignatureFont,
}) {
  final tokens = EventPanelScope.maybeOf(context)?.tokens;
  return showAdaptiveSheet<void>(
    context: context,
    isScrollControlled: true,
    sheetHeightFactor: 0.9,
    maxWidth: 460,
    maxHeight: 640,
    backgroundColor: tokens?.surface ?? Theme.of(context).colorScheme.surface,
    sheetShape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    showDragHandle: true,
    builder: (_) {
      final body = _DmThreadBody(
        userChannelSvc: userChannelSvc,
        peerUserId: peerUserId,
        peerName: peerName,
        peerSignatureFont: peerSignatureFont,
      );
      return tokens == null ? body : HouseColors(palette: HousePalette.fromEvent(tokens), child: body);
    },
  );
}

class _DmThreadBody extends StatefulWidget {
  final UserChannelService userChannelSvc;
  final int peerUserId;
  final String peerName;
  final String? peerSignatureFont;

  const _DmThreadBody({
    required this.userChannelSvc,
    required this.peerUserId,
    required this.peerName,
    required this.peerSignatureFont,
  });

  @override
  State<_DmThreadBody> createState() => _DmThreadBodyState();
}

class _DmThreadBodyState extends State<_DmThreadBody> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final List<Map<String, dynamic>> _messages = [];
  final Set<int> _seenIds = {};
  StreamSubscription? _dmSub;
  StreamSubscription? _deletedSub;
  StreamSubscription? _editedSub;
  bool _loading = true;
  bool _sending = false;
  String? _error;

  int get _myId => widget.userChannelSvc.myProfile?.id ?? -1;

  @override
  void initState() {
    super.initState();
    FunnelClient.instance.screen('dm_thread');
    _dmSub = widget.userChannelSvc.incomingDms.listen(_onIncoming);
    // Taken back by its sender, or reported here: the line simply goes.
    _deletedSub = widget.userChannelSvc.deletedDms.listen((id) {
      if (!mounted) return;
      setState(() => _messages.removeWhere((m) => m['id'] == id));
    });
    // Corrected by its sender: the new words in place, never an append.
    _editedSub = widget.userChannelSvc.editedDms.listen((m) {
      if (!mounted) return;
      final idx = _messages.indexWhere((x) => x['id'] == m['id']);
      if (idx != -1) setState(() => _messages[idx] = m);
    });
    _load();
  }

  @override
  void dispose() {
    _dmSub?.cancel();
    _deletedSub?.cancel();
    _editedSub?.cancel();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final msgs = await widget.userChannelSvc.listDmThread(widget.peerUserId);
      if (!mounted) return;
      setState(() {
        for (final m in msgs) {
          final id = m['id'];
          if (id is int && _seenIds.add(id)) _messages.add(m);
        }
        _loading = false;
      });
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceAll('Exception: ', '');
        _loading = false;
      });
    }
  }

  // Only messages belonging to THIS conversation (between me and the peer).
  bool _belongsHere(Map<String, dynamic> m) {
    final s = m['sender_id'];
    final r = m['recipient_id'];
    return (s == _myId && r == widget.peerUserId) ||
        (s == widget.peerUserId && r == _myId);
  }

  void _onIncoming(Map<String, dynamic> m) {
    if (!_belongsHere(m)) return;
    final id = m['id'];
    if (id is! int || !_seenIds.add(id)) return;
    setState(() => _messages.add(m));
    // An incoming message from the peer is now on-screen → mark the thread read.
    if (m['sender_id'] == widget.peerUserId) {
      widget.userChannelSvc.markDmRead(widget.peerUserId);
    }
    _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final msg = await widget.userChannelSvc.sendDirectMessage(
        widget.peerUserId,
        text,
      );
      _input.clear();
      final id = msg['id'];
      if (id is int && _seenIds.add(id)) {
        setState(() => _messages.add(msg));
      }
      _scrollToBottom();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(content: Text(e.toString().replaceAll('Exception: ', ''))),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.max,
      children: [
        _header(scheme),
        Expanded(child: _content(scheme)),
        _composer(scheme),
      ],
    );
  }

  Widget _header(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 2, 8, 8),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: context.house.hairline),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: SignatureText(
              name: widget.peerName,
              font: widget.peerSignatureFont,
              style: TextStyle(color: context.house.text, fontSize: MimiType.section),
            ),
          ),
          // The house circle for the one icon-only control up here.
          MimiCircleButton(
            tooltip: 'Close',
            icon: Icons.close,
            onCard: true,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
      ),
    );
  }

  Widget _content(ColorScheme scheme) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_error!, style: TextStyle(color: context.house.danger)),
        ),
      );
    }
    if (_messages.isEmpty) {
      return Center(
        child: Text(
          'No messages yet. Say hello!',
          style: TextStyle(color: context.house.muted),
        ),
      );
    }
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      itemCount: _messages.length,
      itemBuilder: (context, i) {
        final m = _messages[i];
        final mine = m['sender_id'] == _myId;
        // Show the peer's signature only at the start of a run of their
        // messages (like the community chat).
        final prev = i > 0 ? _messages[i - 1] : null;
        final showName =
            !mine && (prev == null || prev['sender_id'] != m['sender_id']);
        final id = m['id'];
        return _MessageRow(
          text: '${m['body']}',
          mine: mine,
          time: _formatTime(m['inserted_at']),
          edited: (m['edited_at'] ?? '').toString().isNotEmpty,
          senderName: showName ? widget.peerName : null,
          senderFont: widget.peerSignatureFont,
          onMore: id is int ? () => _messageActions(id, mine: mine, body: '${m['body']}') : null,
        );
      },
    );
  }

  // DELETE + REPORT. Your own message you may take back; theirs you may
  // report (Mimi's team only – a direct message has no hosts).
  Future<void> _messageActions(int id, {required bool mine, String body = ''}) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: MimiCard.rows(
            rows: [
              if (mine)
                MimiRow(
                  icon: Icons.edit_outlined,
                  title: 'Edit',
                  subtitle: "Fix it for both of you – it isn't sent again",
                  onTap: () => Navigator.of(ctx).pop('edit'),
                ),
              if (mine)
                MimiRow(
                  icon: Icons.delete_outline,
                  title: 'Delete',
                  subtitle: 'Take it back for both of you',
                  onTap: () => Navigator.of(ctx).pop('delete'),
                )
              else
                MimiRow(
                  icon: Icons.flag_outlined,
                  title: 'Report',
                  subtitle: "You won't see it any more",
                  onTap: () => Navigator.of(ctx).pop('report'),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    final messenger = ScaffoldMessenger.of(context);

    if (choice == 'edit') {
      final next = await showEditMessageDialog(
        context,
        initial: body,
        maxLength: 4000,
        note: 'They see the new words, marked edited. They are not notified again.',
      );
      if (next == null || !mounted) return;
      final err = await widget.userChannelSvc.editDm(id, next);
      if (!mounted) return;
      if (err != null) {
        messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: kHouseDangerFill));
      }
      return;
    }

    if (choice == 'delete') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Delete this message?'),
          content: const Text("It goes for both of you. This can't be undone."),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
            FilledButton(
              style: mimiDangerStyle(),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Delete'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      final err = await widget.userChannelSvc.deleteDm(id);
      if (err != null && mounted) {
        messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: kHouseDangerFill));
      }
      return;
    }

    final reason = await showModalBottomSheet<(bool, String?)>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const MimiHeading("What's wrong with it?"),
              const SizedBox(height: 4),
              Text(
                "It goes to Mimi's team. They're never told who reported it.",
                style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: context.house.muted),
              ),
              const SizedBox(height: 12),
              MimiCard.rows(
                indent: 0,
                rows: [
                  for (final (value, label) in BuildChannelService.messageReportReasons)
                    InkWell(
                      onTap: () => Navigator.of(ctx).pop((true, value)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                        child: Text(label, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w600, color: context.house.text)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Center(
                child: MimiLink(
                  label: 'Report without a reason',
                  onPressed: () => Navigator.of(ctx).pop((true, null)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (reason == null || reason.$1 != true || !mounted) return;
    final err = await widget.userChannelSvc.reportDm(id, reason: reason.$2);
    if (!mounted) return;
    messenger.showSnackBarCapped(
      err == null
          ? const SnackBar(content: Text("Thanks – Mimi's team will take a look."))
          : SnackBar(content: Text(err), backgroundColor: kHouseDangerFill),
    );
  }

  Widget _composer(ColorScheme scheme) {
    // The sheet lifts the composer above the keyboard itself.
    final kbInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: kbInset),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 8, 10),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  decoration: InputDecoration(
                    hintText: 'Message…',
                    filled: true,
                    // The house grey ground, the same the pills stand on.
                    fillColor: context.house.circle,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              // SEND is this sheet's one main action, so it wears the house
              // primary: sky fill, dark ink (white on sky blue was the
              // unreadable pairing), the grey ground while a send is out.
              IconButton.filled(
                style: IconButton.styleFrom(
                  backgroundColor: MimiBrand.skyBlue,
                  foregroundColor: kMimiOnSky,
                  disabledBackgroundColor: context.house.circle,
                ),
                onPressed: _sending ? null : _send,
                icon: _sending
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: context.house.ink,
                        ),
                      )
                    : const Icon(Icons.arrow_upward, color: kMimiOnSky),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _formatTime(dynamic iso) {
  final dt = DateTime.tryParse('${iso ?? ''}')?.toLocal();
  if (dt == null) return '';
  final h = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
  final m = dt.minute.toString().padLeft(2, '0');
  final ap = dt.hour < 12 ? 'AM' : 'PM';
  return '$h:$m $ap';
}

class _MessageRow extends StatelessWidget {
  final String text;
  final bool mine;
  final String time;
  final bool edited;
  final String? senderName;
  final String? senderFont;

  /// Delete (mine) or Report (theirs): on a long-press, and on the "…"
  /// beside the time for a mouse, a keyboard or a screen reader.
  final VoidCallback? onMore;

  const _MessageRow({
    required this.text,
    required this.mine,
    required this.time,
    this.edited = false,
    this.senderName,
    this.senderFont,
    this.onMore,
  });

  Widget _more(BuildContext context) => IconButton(
        tooltip: 'Message options',
        onPressed: onMore,
        icon: const Icon(Icons.more_horiz),
        iconSize: 16,
        color: context.house.muted,
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 28, height: 20),
        style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      );

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Column(
        crossAxisAlignment: mine
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          if (senderName != null)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 2),
              child: SignatureText(
                name: senderName!,
                font: senderFont,
                style: TextStyle(fontSize: MimiType.rowLine, color: context.house.muted),
              ),
            ),
          GestureDetector(
            onLongPress: onMore,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              constraints: BoxConstraints(
                maxWidth: MediaQuery.of(context).size.width * 0.74,
              ),
              // Mine on the sky fill in dark ink (white on sky blue does not
              // read); theirs on the house grey.
              decoration: BoxDecoration(
                color: mine ? MimiBrand.skyBlue : context.house.circle,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Text(
                text,
                style: TextStyle(
                  fontSize: MimiType.lead,
                  color: mine ? kMimiOnSky : context.house.text,
                ),
              ),
            ),
          ),
          if (time.isNotEmpty || edited || onMore != null)
            Padding(
              padding: const EdgeInsets.only(top: 2, left: 4, right: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (mine && onMore != null) _more(context),
                  if (time.isNotEmpty || edited)
                    Text(
                      // An edited message says so, beside when it was sent.
                      [if (time.isNotEmpty) time, if (edited) 'edited'].join(' · '),
                      style: TextStyle(fontSize: MimiType.micro, color: context.house.muted),
                    ),
                  if (!mine && onMore != null) _more(context),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
