import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../renderer/design_tokens.dart';
import '../services/funnel_client.dart';
import 'signature_text.dart';
import 'person_sheet.dart';
import '../services/build_channel_service.dart';
import '../snackbar_ext.dart';
import 'event_panel.dart';
// The one error red only: a warning is a meaning and is not re-themed.
import 'mimi_ui.dart' show MimiType;
import 'text_roles.dart';
import 'edit_message_dialog.dart';
import 'mimi_explainer.dart';
import 'mimi_star.dart';
import 'mimi_decision.dart' show saveAnswerPromise;
import 'send_time_picker.dart';
import '../services/open_external_url.dart';
import 'house_palette.dart';
import '../ui/alerts_compose_screen.dart' show showAlertsComposeDialog;

/// ============================================================================
/// CommunityChatPanel
/// ============================================================================
///
/// Person-to-person chat between the humans on an event, hosted by a modal or a
/// pane (see [showCommunityChatDialog]) – multi-user, persisted, and live (no
/// AI). (Its floating card mode, with minimize/magnify, had no caller left and
/// went: CLEANUP-PLAN §9 row 9.)
///
/// Data flow:
///   • On open, calls channel.loadMessages() for the latest page.
///   • Listens to the channel (ChangeNotifier) for live appends via the
///     new_message broadcast → channel.chatMessages updates → we rebuild.
///   • Sending goes through channel.sendMessage(); the server broadcast is what
///     actually adds the message to the list (no optimistic insert).
///   • Scroll to top loads older pages (before_id cursor).
class CommunityChatPanel extends StatefulWidget {
  final BuildChannelService channel;
  final DesignTokens tokens;
  final int currentUserId;
  final VoidCallback onClose;

  /// EVENTS (guests have a voice): the viewer's roster member key as the
  /// server sees it (`BuildChannelService.memberKey`) — an account id or
  /// the "guest:…" participant token. A link guest has no account id, so
  /// "mine" is decided by this key against the message's `sender_key`.
  final String? currentMemberKey;

  /// CHROMELESS = the frame around it already says what it is: "the box has
  /// its own header, so do not draw a second one over it" — and with
  /// no header there is no close button either, which is right for a pane
  /// that is not going anywhere. Same distinction TimelineScreen draws
  /// between `embedded` and `chromeless`, for the same reason.
  final bool chromeless;

  // NO "TO" PICKER (owner, Sep 25 2026 – MESSAGES-PLAN). A host's composer
  // used to carry one: Everyone posted here, and every narrower audience
  // went privately to those people and never appeared in the chat – one box
  // doing two jobs, under names that read like channels. This is the
  // conversation, the same box for a host as for a guest.
  //
  // SCHEDULE IT HERE (owner, Sep 25 2026): the desk's one-way "Message
  // people" was kept for two things – a smaller group, and a message that
  // goes later. The chat already is the smaller group (the people who
  // answered on an open event; on an invite-only one, the chat goes quiet
  // for whoever said no), so a host's box gets the other: a clock beside
  // Send. What they schedule sits at the foot of THEIR chat until it goes –
  // a guest never sees it early.

  /// WRITING TAKES AN ACCOUNT (owner, Sep 25 2026): everyone the event lets
  /// in reads the chat, but only someone signed in writes – a name or an
  /// email is not enough of a gate against somebody who found the link. A
  /// signed-out viewer gets "Sign in to write" where the box would be, and
  /// this is what it opens. Null where there is no sign-in to offer.
  final VoidCallback? onSignIn;

  const CommunityChatPanel({
    super.key,
    required this.channel,
    required this.tokens,
    required this.currentUserId,
    required this.onClose,
    this.currentMemberKey,
    this.chromeless = false,
    this.onSignIn,
  });

  @override
  State<CommunityChatPanel> createState() => _CommunityChatPanelState();
}

class _CommunityChatPanelState extends State<CommunityChatPanel> {
  final TextEditingController _input = TextEditingController();
  final ScrollController _listScroll = ScrollController();

  bool _sending = false;
  bool _loadingOlder = false;
  bool _hasMore = true;
  int _lastCount = 0;

  @override
  void initState() {
    super.initState();
    widget.channel.addListener(_onChannelChange);
    _listScroll.addListener(_onScroll);
    _initialLoad();
    if (!_signedOut) _noteSignInReturn();
  }

  /// Signed out: no account id (the guest screen passes -1).
  bool get _signedOut => widget.currentUserId <= 0;

  String get _signInKey => 'chat_sign_in_pending_${widget.channel.buildId}';

  // "Sign in to write" tapped on this device for this event, and now the chat
  // opens signed in: the tap worked. Counted once.
  Future<void> _noteSignInReturn() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_signInKey) != true) return;
      await prefs.remove(_signInKey);
      FunnelClient.instance.track('chat_sign_in_returned', buildId: widget.channel.buildId);
    } catch (_) {}
  }

  Future<void> _signIn(String door) async {
    FunnelClient.instance.track('chat_sign_in_tapped', buildId: widget.channel.buildId, props: {'door': door});
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_signInKey, true);
    } catch (_) {}
    widget.onSignIn?.call();
  }

  @override
  void dispose() {
    widget.channel.removeListener(_onChannelChange);
    _input.dispose();
    _listScroll.dispose();
    super.dispose();
  }

  Future<void> _initialLoad() async {
    final res = await widget.channel.loadMessages();
    if (widget.channel.isHost) await widget.channel.loadScheduledChat();
    if (!mounted) return;
    setState(() => _hasMore = res['hasMore'] == true);
    _jumpToBottom();
  }

  void _onChannelChange() {
    if (!mounted) return;
    final count = widget.channel.chatMessages.length;
    // A new live message arrived (count grew) → keep view pinned to bottom.
    final grew = count > _lastCount;
    _lastCount = count;
    setState(() {});
    if (grew) _scrollToBottom();
  }

  void _onScroll() {
    if (_listScroll.position.pixels <= 40 && _hasMore && !_loadingOlder) {
      _loadOlder();
    }
  }

  Future<void> _loadOlder() async {
    final msgs = widget.channel.chatMessages;
    if (msgs.isEmpty) return;
    setState(() => _loadingOlder = true);
    final smallestId = msgs.first['id'];
    final res = await widget.channel.loadMessages(
      beforeId: smallestId is int ? smallestId : null,
    );
    if (!mounted) return;
    setState(() {
      _loadingOlder = false;
      _hasMore = res['hasMore'] == true;
    });
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    _input.clear();
    final err = await widget.channel.sendMessage(text);
    if (!mounted) return;
    // Writing takes an account: a session the server does not know as signed
    // in keeps its words and is offered the way in.
    if (widget.channel.lastSendMessageCode == 'sign_in_required') {
      _input.text = text;
      setState(() => _sending = false);
      if (widget.onSignIn != null) _signIn('send');
      return;
    }
    setState(() => _sending = false);
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(err), backgroundColor: kHouseDangerFill),
      );
    } else {
      _scrollToBottom();
    }
  }

  /// THE CLOCK BESIDE SEND (hosts): the words in the box, at a day and time
  /// they pick. It goes in the chat as them at that moment.
  Future<void> _schedule() async {
    final text = _input.text.trim();
    final messenger = ScaffoldMessenger.of(context);
    if (text.isEmpty) {
      messenger.showSnackBarCapped(const SnackBar(content: Text('Write the message first, then pick when it goes.')));
      return;
    }
    FunnelClient.instance.track('chat_schedule_opened', buildId: widget.channel.buildId);
    final at = await pickSendTime(
      context,
      helpText: 'When should it go?',
      onPast: () => messenger.showSnackBarCapped(const SnackBar(content: Text('That time has already passed – pick a later one.'))),
    );
    if (at == null || !mounted) return;
    setState(() => _sending = true);
    final err = await widget.channel.scheduleChatMessage(text, at);
    if (!mounted) return;
    setState(() => _sending = false);
    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: kHouseDangerFill));
      return;
    }
    _input.clear();
    messenger.showSnackBarCapped(SnackBar(content: Text('Scheduled – it goes ${sendTimeLabel(at)}. Only hosts can see it until then.')));
    _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_listScroll.hasClients) {
        _listScroll.animateTo(
          _listScroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _jumpToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_listScroll.hasClients) {
        _listScroll.jumpTo(_listScroll.position.maxScrollExtent);
      }
    });
  }

  // --------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;

    // Fill the host's box.
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!widget.chromeless) _header(t),
        Expanded(child: _messageList(t)),
        _composer(t),
      ],
    );
  }

  Widget _header(DesignTokens t) {
    return Container(
      height: 52,
      padding: const EdgeInsets.only(left: 14, right: 4),
      decoration: BoxDecoration(
        color: t.accentSoft,
        border: Border(bottom: BorderSide(color: t.hairline)),
      ),
      child: Row(
        children: [
          Icon(Icons.forum_outlined, size: 18, color: t.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Chat',
              style: TextStyle(
                fontFamily: t.bodyFamily,
                fontWeight: FontWeight.w600,
                fontSize: MimiType.rowTitle,
                color: t.textStrong,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton(
            tooltip: 'Close',
            iconSize: 18,
            color: t.textMuted,
            icon: const Icon(Icons.close),
            onPressed: widget.onClose,
          ),
        ],
      ),
    );
  }

  String _emptyLine() {
    if (!widget.channel.isHost) {
      return 'Ask the host a question, or say hi to everyone coming.';
    }
    if (widget.channel.build?['visibility'] == 'hidden') {
      return 'Only you can open this event, so this is a place for notes.';
    }
    return 'Say hi, or post an update for everyone coming.';
  }

  Widget _messageList(DesignTokens t) {
    final messages = widget.channel.chatMessages;
    // What the hosts scheduled, after everything said so far – where it
    // will land when it goes. Hosts only; the server sends a guest none.
    final scheduled = widget.channel.isHost ? widget.channel.scheduledChat : const <Map<String, dynamic>>[];
    if (messages.isEmpty && scheduled.isEmpty) {
      // Scrolls when it must: at 320 and iOS's largest text the empty state
      // is taller than the room the composer leaves, and it overflowed by
      // 298px (found by a test, Sep 23).
      return Center(
        child: SingleChildScrollView(
         child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // The house empty state in the event's colours (EventPanelEmpty's
              // circle and heading); the line under it is worded per reader.
              eventPanelIconDot(t, Icons.forum_outlined, size: 56, house: context.house),
              const SizedBox(height: 12),
              Text('No messages yet', textAlign: TextAlign.center, style: roleStyle(TextRole.section, tokens: t, house: context.house)),
              const SizedBox(height: 4),
              // WORDED FOR WHO IS READING (walk, Sep 22). A guest was told to
              // "use it for personal notes if the event is private" – about an
              // event that is plainly not theirs. Notes are the owner's, and
              // only on an event nobody else can open.
              Text(
                _emptyLine(),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: t.bodyFamily,
                  fontSize: MimiType.rowLine,
                  color: t.textMuted,
                ),
              ),
            ],
          ),
         ),
        ),
      );
    }

    final said = messages.length + (_loadingOlder ? 1 : 0);
    return ListView.builder(
      controller: _listScroll,
      padding: const EdgeInsets.all(14),
      itemCount: said + (scheduled.isEmpty ? 0 : scheduled.length + 1),
      itemBuilder: (context, i) {
        if (i >= said) {
          final j = i - said;
          return j == 0 ? _scheduledHeading(t) : _scheduledBubble(t, scheduled[j - 1]);
        }
        if (_loadingOlder && i == 0) {
          return const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Center(
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        final msgIndex = i - (_loadingOlder ? 1 : 0);
        final msg = messages[msgIndex];

        final dt = DateTime.tryParse(
          (msg['inserted_at'] ?? '').toString(),
        )?.toLocal();

        bool showDivider = false;
        if (msgIndex == 0) {
          showDivider = true;
        } else {
          final prevDt = DateTime.tryParse(
            (messages[msgIndex - 1]['inserted_at'] ?? '').toString(),
          )?.toLocal();
          if (dt != null && prevDt != null) {
            if (dt.year != prevDt.year ||
                dt.month != prevDt.month ||
                dt.day != prevDt.day) {
              showDivider = true;
            }
          }
        }

        String dividerText = '';
        if (showDivider && dt != null) {
          final now = DateTime.now();
          final isToday =
              dt.year == now.year && dt.month == now.month && dt.day == now.day;
          final yesterday = now.subtract(const Duration(days: 1));
          final isYesterday =
              dt.year == yesterday.year &&
              dt.month == yesterday.month &&
              dt.day == yesterday.day;

          if (isToday) {
            dividerText = 'Today';
          } else if (isYesterday) {
            dividerText = 'Yesterday';
          } else {
            const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
            const months = [
              'Jan',
              'Feb',
              'Mar',
              'Apr',
              'May',
              'Jun',
              'Jul',
              'Aug',
              'Sep',
              'Oct',
              'Nov',
              'Dec',
            ];
            dividerText =
                '${weekdays[dt.weekday - 1]}, ${months[dt.month - 1]} ${dt.day}';
            if (dt.year != now.year) {
              dividerText += ', ${dt.year}';
            }
          }
        }

        bool showTime = true;
        if (msgIndex < messages.length - 1) {
          final nextMsg = messages[msgIndex + 1];
          final nextDt = DateTime.tryParse(
            (nextMsg['inserted_at'] ?? '').toString(),
          )?.toLocal();
          if (nextMsg['user_id'] == msg['user_id'] &&
              dt != null &&
              nextDt != null) {
            if (nextDt.difference(dt).inMinutes <= 5 &&
                nextDt.day == dt.day &&
                nextDt.month == dt.month &&
                nextDt.year == dt.year) {
              showTime = false;
            }
          }
        }

        final bubbleWidget = _bubble(t, msg, showTime: showTime);

        if (showDivider && dividerText.isNotEmpty) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 16),
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: t.surfaceInset,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      dividerText,
                      style: TextStyle(
                        fontSize: MimiType.caption,
                        fontWeight: FontWeight.w600,
                        color: t.textMuted,
                        fontFamily: t.bodyFamily,
                      ),
                    ),
                  ),
                ),
              ),
              bubbleWidget,
            ],
          );
        }

        return bubbleWidget;
      },
    );
  }

  Widget _bubble(
    DesignTokens t,
    Map<String, dynamic> msg, {
    bool showTime = true,
  }) {
    final senderId = msg['user_id'];
    final senderKey = msg['sender_key']?.toString();
    final isMine = (senderId != null && senderId == widget.currentUserId) ||
        (senderKey != null &&
            widget.currentMemberKey != null &&
            senderKey == widget.currentMemberKey);
    final sender = (msg['sender'] as Map?) ?? const {};
    final name = identityName(
      signatureName: sender['signature_name']?.toString(),
      username: sender['username']?.toString(),
      fallback: 'Member',
    );
    final signatureFont = sender['signature_font']?.toString();
    final body = (msg['body'] ?? '').toString();

    final dt = DateTime.tryParse(
      (msg['inserted_at'] ?? '').toString(),
    )?.toLocal();
    String timeStr = '';
    String fullDateStr = '';
    if (dt != null) {
      final h = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
      final m = dt.minute.toString().padLeft(2, '0');
      final ap = dt.hour < 12 ? 'AM' : 'PM';
      timeStr = '$h:$m $ap';

      const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      const months = [
        'Jan',
        'Feb',
        'Mar',
        'Apr',
        'May',
        'Jun',
        'Jul',
        'Aug',
        'Sep',
        'Oct',
        'Nov',
        'Dec',
      ];
      fullDateStr =
          '${weekdays[dt.weekday - 1]}, ${months[dt.month - 1]} ${dt.day}, ${dt.year} $timeStr';
    }

    // ALERTS-PLAN §5.4 — MIMI IS NOT A PERSON IN THE ROOM. A platform message
    // is drawn as a notice across the room rather than as somebody's bubble:
    // it has no side, no signature and nothing to reply to. Every message the
    // platform posts carries `sender.mimi`; the room's own facts also carry a
    // `room:<kind>`, and both are checked so a host-approved line Mimi was
    // asked to post reads the same way.
    // DELETE + REPORT. Your own message you may take back; a host may remove
    // anyone's (Mimi's included); anybody else's you may report. The server
    // holds the same rules — this only decides what to offer.
    final rawId = msg['id'];
    final msgId = rawId is num ? rawId.toInt() : int.tryParse('${rawId ?? ''}');
    final kindStr = (msg['kind'] ?? '').toString();
    final canDelete = msgId != null && (isMine || widget.channel.isHost);
    final canReport = msgId != null && !isMine;
    // EDIT: your own words only, never Mimi's or the room's (a `kind`).
    final canEdit = msgId != null && isMine && kindStr.isEmpty && sender['mimi'] != true;
    final edited = (msg['edited_at'] ?? '').toString().isNotEmpty;
    // ASSISTANT-BLUEPRINT §3.4: a host answering a guest's question here can
    // keep the answer – the next person who asks it gets it from Mimi.
    final canAnswer = msgId != null && widget.channel.isHost && !isMine && sender['mimi'] != true && kindStr.isEmpty && body.trim().isNotEmpty;
    // BLAST THIS (owner, Sep 29 2026): the chat never leaves the app, so a
    // host who wants their own message to reach everyone outside it sends it
    // on as a blast – one tap, through the composer and its rules.
    final canBlast = msgId != null && widget.channel.isHost && isMine && kindStr.isEmpty && body.trim().isNotEmpty;
    final VoidCallback? onMore = (canDelete || canReport)
        ? () => _messageActions(t, msgId, canDelete: canDelete, canReport: canReport, isMine: isMine,
              editBody: canEdit ? body : null, answerBody: canAnswer ? body : null, blastBody: canBlast ? body : null)
        : null;

    if (sender['mimi'] == true || kindStr.startsWith('room:')) {
      // WHO IS MIMI: the first Mimi post in this event's chat carries the
      // server's introduction (`meta.intro`, Autogenesis.MimiIntro). A host
      // turned Mimi on and needs no introduction, so theirs is not drawn.
      final meta = msg['meta'];
      final intro = (meta is Map && !widget.channel.isHost) ? (meta['intro'] ?? '').toString().trim() : '';
      // UX-AUDIT-3 M2: "The date is set" is the moment a date-to-be-picked
      // event becomes real – so it carries the way into everyone's calendar,
      // the event's own calendar file (which now has the date).
      final ics = kindStr == 'room:poll' ? widget.channel.icsUrl : null;
      return _notice(t, body, timeStr, fullDateStr, onMore: onMore, intro: intro, calendarUrl: ics);
    }

    Widget bubble = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      constraints: const BoxConstraints(maxWidth: 360),
      decoration: BoxDecoration(
        color: isMine ? t.accent : t.surfaceInset,
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(14),
          topRight: const Radius.circular(14),
          bottomLeft: Radius.circular(isMine ? 14 : 4),
          bottomRight: Radius.circular(isMine ? 4 : 14),
        ),
      ),
      child: Text(
        body,
        style: TextStyle(
          color: isMine ? t.onAccent : t.textStrong,
          fontSize: MimiType.body,
          fontFamily: t.bodyFamily,
        ),
      ),
    );

    if (fullDateStr.isNotEmpty) {
      // With message actions a long-press belongs to them, so the date moves
      // to a tap (it still shows on hover).
      bubble = Tooltip(
        message: fullDateStr,
        triggerMode: onMore == null ? null : TooltipTriggerMode.tap,
        child: bubble,
      );
    }

    if (onMore != null) {
      bubble = GestureDetector(onLongPress: onMore, child: bubble);
    }

    final timeWidget = (showTime && timeStr.isNotEmpty)
        ? Padding(
            padding: EdgeInsets.only(
              top: 3,
              left: isMine ? 0 : 4,
              right: isMine ? 4 : 0,
            ),
            child: Text(
              // An edited message says so, beside when it was sent.
              edited ? '$timeStr · edited' : timeStr,
              style: TextStyle(
                fontSize: MimiType.micro,
                color: t.textFaint,
                fontFamily: t.bodyFamily,
              ),
            ),
          )
        : (edited
            ? Padding(
                padding: EdgeInsets.only(top: 3, left: isMine ? 0 : 4, right: isMine ? 4 : 0),
                child: Text('edited',
                    style: TextStyle(fontSize: MimiType.micro, color: t.textFaint, fontFamily: t.bodyFamily)),
              )
            : const SizedBox.shrink());

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: isMine
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        children: [
          Flexible(
            child: Column(
              crossAxisAlignment: isMine
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
              children: [
                bubble,
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  // THE NAME UNDER A MESSAGE OPENS THE PERSON. It is the
                  // commonest "who is this?" in the product — somebody you
                  // have not met is talking in a room you were both invited
                  // to — and the sheet's gates are the server's, so a name
                  // that cannot be opened simply is not.
                  //
                  // Not on your own messages: you know who you are.
                  //
                  // The "…" beside it is the long-press made visible — for a
                  // mouse, a keyboard and a screen reader, none of which can
                  // discover a long-press. Always on the inside edge.
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isMine && onMore != null) _moreButton(t, onMore),
                      Flexible(
                        child: GestureDetector(
                          // UX-AUDIT-2 M3: "A guest" (the host keeps the
                          // guest list to themselves) has no card to open.
                          onTap: (isMine || senderKey == null || senderKey.isEmpty || senderKey == 'anonymous')
                              ? null
                              : () => showPersonSheet(
                                    context,
                                    widget.channel.personCard,
                                    senderKey,
                                  ),
                          child: SignatureText(
                            name: name,
                            font: signatureFont,
                            textAlign: isMine ? TextAlign.right : TextAlign.left,
                            style: TextStyle(fontSize: MimiType.rowLine, color: t.textMuted),
                          ),
                        ),
                      ),
                      if (!isMine && onMore != null) _moreButton(t, onMore),
                    ],
                  ),
                ),
                timeWidget,
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// ALERTS-PLAN §5.4 — the platform's own voice, drawn as a notice.
  ///
  /// Deliberately the full width and centred rather than a left-hand bubble:
  /// a bubble on the left is a person who is not you, and the whole point of
  /// this line is that everybody in the room got exactly the same words.
  Widget _notice(
    DesignTokens t,
    String body,
    String timeStr,
    String fullDateStr, {
    VoidCallback? onMore,
    String intro = '',
    String? calendarUrl,
  }) {
    // Tapping "Mimi" says who she is – the one door to her card.
    void who() => showMimiExplainer(
          context,
          door: 'chat',
          buildId: widget.channel.buildId,
          hostName: widget.channel.ownerSignatureName,
          eventTitle: widget.channel.appTitle,
          tokens: t,
          viewerIsHost: widget.channel.isHost,
        );

    Widget card = Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: t.accentSoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Semantics(
                button: true,
                label: kMimiExplainerTitle,
                excludeSemantics: true,
                // The node carries the tap itself (WALK-LOG journey 7).
                onTap: who,
                child: InkWell(
                  onTap: who,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // A guest surface: the calm star in its disc, always.
                        const MimiStar(size: 20),
                        const SizedBox(width: 6),
                        Text(
                          'Mimi',
                          style: TextStyle(
                            fontSize: MimiType.label,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.2,
                            color: t.textMuted,
                            fontFamily: t.bodyFamily,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const Spacer(),
              if (timeStr.isNotEmpty)
                Text(
                  timeStr,
                  style: TextStyle(
                    fontSize: MimiType.micro,
                    color: t.textFaint,
                    fontFamily: t.bodyFamily,
                  ),
                ),
              if (onMore != null) ...[
                const SizedBox(width: 2),
                _moreButton(t, onMore),
              ],
            ],
          ),
          const SizedBox(height: 5),
          Text(
            body,
            style: TextStyle(
              color: t.textStrong,
              fontSize: MimiType.body,
              height: 1.35,
              fontFamily: t.bodyFamily,
            ),
          ),
          // The one-time hello, as plain words. It ended in a "Who's Mimi?"
          // link until Sep 17 2026 (owner: overdone) – her name above is the
          // one door to her card.
          if (intro.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              intro,
              style: TextStyle(
                color: t.textMuted,
                fontSize: MimiType.rowLine,
                height: 1.35,
                fontFamily: t.bodyFamily,
              ),
            ),
          ],
          if (calendarUrl != null) ...[
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: () => openExternalUrl(calendarUrl),
              icon: Icon(Icons.event_available, size: 16, color: t.accent),
              label: Text('Add to calendar', style: TextStyle(color: t.accent, fontWeight: FontWeight.w700)),
              style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
            ),
          ],
        ],
      ),
    );

    if (fullDateStr.isNotEmpty) {
      card = Tooltip(
        message: fullDateStr,
        triggerMode: onMore == null ? null : TooltipTriggerMode.tap,
        child: card,
      );
    }

    if (onMore != null) {
      card = GestureDetector(onLongPress: onMore, child: card);
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: card,
    );
  }

  // ── SCHEDULED (hosts only) ────────────────────────────────────────────────

  /// Over the scheduled messages: what they are, and that only hosts see them.
  Widget _scheduledHeading(DesignTokens t) => Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 12),
        child: Row(
          children: [
            Expanded(child: Divider(color: t.hairline, height: 1)),
            // Wraps at a large text size rather than pushing past the edge.
            Flexible(
              flex: 4,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Text(
                  'Scheduled – only hosts can see these',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w600, color: t.textMuted, fontFamily: t.bodyFamily),
                ),
              ),
            ),
            Expanded(child: Divider(color: t.hairline, height: 1)),
          ],
        ),
      );

  /// One scheduled message: on the writer's side like their own words, but
  /// outlined rather than filled – it has not been said yet. A tap opens
  /// its controls.
  Widget _scheduledBubble(DesignTokens t, Map<String, dynamic> s) {
    final at = DateTime.tryParse('${s['at'] ?? ''}');
    final off = s['state'] == 'stopped';
    final mine = s['sender_id'] != null && s['sender_id'] == widget.currentUserId;
    final who = mine ? null : (s['sender_name']?.toString());
    final when = at == null ? 'Scheduled' : sendTimeLabel(at);
    final line = off ? "Switched off – it won't go" : [if (who != null && who.isNotEmpty) who, when].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Flexible(
            child: Semantics(
              button: true,
              label: 'Scheduled message: ${s['body'] ?? ''}. $line',
              excludeSemantics: true,
              onTap: () => _scheduledActions(t, s),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => _scheduledActions(t, s),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                      constraints: const BoxConstraints(maxWidth: 360),
                      decoration: BoxDecoration(
                        color: t.surface,
                        borderRadius: const BorderRadius.only(
                          topLeft: Radius.circular(14),
                          topRight: Radius.circular(14),
                          bottomLeft: Radius.circular(14),
                          bottomRight: Radius.circular(4),
                        ),
                        border: Border.all(color: off ? t.hairline : t.accent, width: 1.4),
                      ),
                      child: Text(
                        '${s['body'] ?? ''}',
                        style: TextStyle(
                          color: off ? t.textMuted : t.textStrong,
                          fontSize: MimiType.body,
                          fontFamily: t.bodyFamily,
                          decoration: off ? TextDecoration.lineThrough : null,
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 3, right: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(off ? Icons.schedule_outlined : Icons.schedule, size: 13, color: t.textMuted),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(line, style: TextStyle(fontSize: MimiType.caption, color: t.textMuted, fontFamily: t.bodyFamily)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// A scheduled message's controls – Coming up's own, on its key.
  Future<void> _scheduledActions(DesignTokens t, Map<String, dynamic> s) async {
    FunnelClient.instance.track('chat_scheduled_opened', buildId: widget.channel.buildId);
    final key = '${s['key']}';
    final off = s['state'] == 'stopped';
    final at = DateTime.tryParse('${s['at'] ?? ''}');
    // A CO-HOST'S MESSAGE (review, Sep 25 2026) goes out under their name, so
    // it is theirs to change – anyone hosting may only stop it or turn it
    // back on. The server refuses the rest the same way.
    final mine = s['sender_id'] != null && s['sender_id'] == widget.currentUserId;
    final writer = (s['sender_name']?.toString().trim().isNotEmpty ?? false) ? s['sender_name'].toString() : 'another host';
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: t.surface,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: EventPanelCard(
            tokens: t,
            children: mine
                ? _ownScheduledRows(t, ctx, off: off, at: at)
                : [
                    EventPanelRow(
                      tokens: t,
                      icon: off ? Icons.play_arrow_rounded : Icons.pause_circle_outline,
                      title: off ? 'Turn it back on' : 'Stop it',
                      subtitle: off
                          ? 'It goes at its time. Only $writer can change it.'
                          : "It won't go. Only $writer can change or send it.",
                      onTap: () => Navigator.of(ctx).pop(off ? 'resume' : 'stop'),
                    ),
                  ],
          ),
        ),
      ),
    );
    if (choice == null || !mounted) return;
    await _runScheduledChoice(t, s, key, choice, at);
  }

  /// The writer's own controls on a scheduled message.
  List<Widget> _ownScheduledRows(DesignTokens t, BuildContext ctx, {required bool off, DateTime? at}) => [
        EventPanelRow(
          tokens: t,
          icon: Icons.schedule,
          title: 'Change the time',
          subtitle: at == null ? 'Pick a day and a time' : 'Goes ${sendTimeLabel(at)}',
          onTap: () => Navigator.of(ctx).pop('move'),
        ),
        EventPanelRow(
          tokens: t,
          icon: Icons.edit_outlined,
          title: 'Edit',
          subtitle: 'Change the words before it goes',
          onTap: () => Navigator.of(ctx).pop('edit'),
        ),
        if (off)
          EventPanelRow(
            tokens: t,
            icon: Icons.play_arrow_rounded,
            title: 'Turn it back on',
            subtitle: 'It goes at its time',
            onTap: () => Navigator.of(ctx).pop('resume'),
          )
        else
          EventPanelRow(
            tokens: t,
            icon: Icons.send_outlined,
            title: 'Send now',
            subtitle: 'Post it in the chat now instead',
            onTap: () => Navigator.of(ctx).pop('send_now'),
          ),
        EventPanelRow(
          tokens: t,
          icon: Icons.delete_outline,
          iconColor: context.house.danger,
          titleColor: context.house.danger,
          title: 'Delete',
          subtitle: 'It never goes',
          onTap: () => Navigator.of(ctx).pop('delete'),
        ),
      ];

  /// Carry out what was picked on a scheduled message, through Coming up's
  /// own control on its key.
  Future<void> _runScheduledChoice(DesignTokens t, Map<String, dynamic> s, String key, String choice, DateTime? at) async {
    final messenger = ScaffoldMessenger.of(context);
    DateTime? when;
    String? words;
    if (choice == 'move') {
      when = await pickSendTime(
        context,
        initial: at,
        helpText: 'When should it go?',
        onPast: () => messenger.showSnackBarCapped(const SnackBar(content: Text('That time has already passed – pick a later one.'))),
      );
      if (when == null) return;
    } else if (choice == 'edit') {
      words = await showEditMessageDialog(context, initial: '${s['body'] ?? ''}', background: t.surface, note: 'It goes with these words at its time.');
      if (words == null) return;
    } else if (choice == 'delete') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: t.surface,
          title: const Text('Delete this scheduled message?'),
          content: const Text("It won't go, and it can't be brought back.", style: TextStyle(fontSize: MimiType.body, height: 1.4)),
          actions: [
            TextButton(style: eventPanelLinkStyle(t, house: context.house), onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Keep it')),
            FilledButton(style: eventPanelDangerStyle(), onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Delete')),
          ],
        ),
      );
      if (ok != true) return;
    }
    if (!mounted) return;
    final err = await widget.channel.mimiIntent(choice, key, at: when, words: words, door: 'chat');
    if (!mounted) return;
    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: kHouseDangerFill));
      return;
    }
    // The server's own push redraws the list; this read covers a socket
    // that missed it.
    await widget.channel.loadScheduledChat();
    if (!mounted) return;
    messenger.showSnackBarCapped(SnackBar(
      content: Text(switch (choice) {
        'move' => 'Moved – it goes ${sendTimeLabel(when!)}.',
        'edit' => 'Saved – it goes with your words.',
        'send_now' => 'Sent.',
        'resume' => 'Back on – it goes at its time.',
        'stop' => "Stopped – it won't go.",
        _ => "Deleted – it won't go.",
      }),
    ));
  }

  // ── DELETE + REPORT ───────────────────────────────────────────────────────

  /// The visible door to a message's actions. Small on purpose — it sits in
  /// the name line — but a real button with a label a screen reader reads.
  Widget _moreButton(DesignTokens t, VoidCallback onMore) {
    return IconButton(
      tooltip: 'Message options',
      onPressed: onMore,
      icon: const Icon(Icons.more_horiz),
      iconSize: 16,
      color: t.textFaint,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 28, height: 22),
      style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
    );
  }

  Future<void> _messageActions(
    DesignTokens t,
    int id, {
    required bool canDelete,
    required bool canReport,
    required bool isMine,
    String? editBody,
    String? answerBody,
    String? blastBody,
  }) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: t.surface,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: EventPanelCard(
            tokens: t,
            children: [
              if (answerBody != null)
                EventPanelRow(
                  tokens: t,
                  icon: Icons.question_answer_outlined,
                  title: 'Answer and save',
                  subtitle: 'Reply in the chat, and Mimi answers it with your words next time',
                  onTap: () => Navigator.of(ctx).pop('answer'),
                ),
              if (blastBody != null)
                EventPanelRow(
                  key: const ValueKey('chat-blast-this'),
                  tokens: t,
                  icon: Icons.campaign_outlined,
                  title: 'Blast this',
                  subtitle: 'Send it beyond the chat – to their alerts, a push, and email where Mimi may',
                  onTap: () => Navigator.of(ctx).pop('blast'),
                ),
              if (editBody != null)
                EventPanelRow(
                  tokens: t,
                  icon: Icons.edit_outlined,
                  title: 'Edit',
                  subtitle: "Fix it for everyone – it isn't sent again",
                  onTap: () => Navigator.of(ctx).pop('edit'),
                ),
              if (canDelete)
                EventPanelRow(
                  tokens: t,
                  icon: Icons.delete_outline,
                  iconColor: context.house.danger,
                  titleColor: context.house.danger,
                  title: 'Delete',
                  subtitle: isMine ? 'Take it back for everyone' : 'Remove it from the chat for everyone',
                  onTap: () => Navigator.of(ctx).pop('delete'),
                ),
              if (canReport)
                EventPanelRow(
                  tokens: t,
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
    if (!mounted) return;
    if (choice == 'answer' && answerBody != null) await _answerAndSave(t, answerBody);
    if (choice == 'blast' && blastBody != null) {
      await showAlertsComposeDialog(context, widget.channel, initialMessage: blastBody, door: 'chat', tokens: t);
    }
    if (choice == 'edit' && editBody != null) await _edit(t, id, editBody);
    if (choice == 'delete') await _confirmDelete(t, id, isMine: isMine);
    if (choice == 'report') await _report(t, id);
  }

  /// Post the host's answer in the chat, then keep it as a saved answer
  /// (source "chat"). The post is the host's own message, as it would be if
  /// they had typed it in the box; only the saving is new.
  Future<void> _answerAndSave(DesignTokens t, String question) async {
    final answer = await showEditMessageDialog(
      context,
      initial: '',
      title: 'Answer and save',
      note: '“${question.length > 140 ? '${question.substring(0, 140)}…' : question}”\n'
          'Posts in the chat as you, and keeps these words as a saved answer – '
          '${saveAnswerPromise(widget.channel.desk, where: 'chat')}.',
      background: t.surface,
      saveLabel: 'Post and save',
      maxLength: 600,
    );
    if (answer == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final err = await widget.channel.sendMessage(answer);
    if (!mounted) return;
    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: kHouseDangerFill));
      return;
    }
    try {
      await widget.channel.answers(op: 'save', answer: {'q': question, 'a': answer}, source: 'chat');
      if (!mounted) return;
      final next = saveAnswerPromise(widget.channel.desk, where: 'chat');
      messenger.showSnackBarCapped(SnackBar(content: Text('Posted – and saved. ${next[0].toUpperCase()}${next.substring(1)}.')));
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBarCapped(SnackBar(content: Text('Posted, but not saved: $e')));
    }
  }

  Future<void> _edit(DesignTokens t, int id, String body) async {
    final next = await showEditMessageDialog(
      context,
      initial: body,
      background: t.surface,
      note: "Everyone sees the new words, marked edited. Nobody is notified again.",
    );
    if (next == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final err = await widget.channel.editMessage(id, next);
    if (!mounted) return;
    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: kHouseDangerFill));
    }
  }

  Future<void> _confirmDelete(DesignTokens t, int id, {required bool isMine}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: t.surface,
        title: const Text('Delete this message?'),
        content: Text(
          isMine ? "It goes for everyone in the chat. This can't be undone." : "It goes for everyone in the chat, and nobody is told. This can't be undone.",
          style: const TextStyle(fontSize: MimiType.body, height: 1.4),
        ),
        actions: [
          TextButton(
            style: eventPanelLinkStyle(t, house: context.house),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: eventPanelDangerStyle(),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final err = await widget.channel.deleteMessage(id);
    if (!mounted) return;
    if (err != null) {
      messenger.showSnackBarCapped(SnackBar(content: Text(err), backgroundColor: kHouseDangerFill));
    }
  }

  Future<void> _report(DesignTokens t, int id) async {
    // A reason is optional: the sheet's own "Report" sends without one.
    final picked = await showModalBottomSheet<(bool, String?)>(
      context: context,
      backgroundColor: t.surface,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                "What's wrong with it?",
                style: t.headingStyle('h3').copyWith(fontSize: MimiType.section, fontWeight: FontWeight.w800, color: t.textStrong),
              ),
              const SizedBox(height: 4),
              Text(
                'It goes to Mimi\'s team, and to the hosts when a guest said it. Nobody is told who reported it.',
                style: TextStyle(fontSize: MimiType.rowLine, height: 1.35, color: t.textMuted, fontFamily: t.bodyFamily),
              ),
              const SizedBox(height: 12),
              EventPanelCard(
                tokens: t,
                indent: 0,
                children: [
                  for (final (value, label) in BuildChannelService.messageReportReasons)
                    InkWell(
                      onTap: () => Navigator.of(ctx).pop((true, value)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                        child: Text(label, style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w600, color: t.text)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.center,
                child: TextButton(
                  style: eventPanelLinkStyle(t, house: context.house),
                  onPressed: () => Navigator.of(ctx).pop((true, null)),
                  child: const Text('Report without a reason'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || picked.$1 != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final err = await widget.channel.reportMessage(id, reason: picked.$2);
    if (!mounted) return;
    messenger.showSnackBarCapped(
      err == null
          ? const SnackBar(content: Text("Thanks – the hosts and Mimi's team will take a look."))
          : SnackBar(content: Text(err), backgroundColor: kHouseDangerFill),
    );
  }

  /// ALERTS-PLAN §2.6 — a closed room keeps its feed and loses its composer.
  /// The host is never stopped by it, and neither is Mimi, so the surface
  /// stays the place the event narrates itself.
  bool get _repliesOff =>
      widget.channel.eventDetails['chat_closed'] == true &&
      !widget.channel.isHost;

  Widget _composer(DesignTokens t) {
    if (_signedOut && !_repliesOff) return _signInBar(t);
    if (_repliesOff) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        decoration: BoxDecoration(
          color: t.surface,
          border: Border(top: BorderSide(color: t.hairline)),
        ),
        child: Text(
          "Replies are off for this event – you'll still see updates here.",
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: MimiType.rowLine,
            color: t.textMuted,
            fontFamily: t.bodyFamily,
          ),
        ),
      );
    }

    final inputRow = Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              controller: _input,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _send(),
              style: TextStyle(fontSize: MimiType.body, fontFamily: t.bodyFamily),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Message…',
                hintStyle: TextStyle(color: t.textFaint),
                filled: true,
                fillColor: t.surfaceInset,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          // A host's message can go later (owner, Sep 25 2026).
          if (widget.channel.isHost) ...[
            const SizedBox(width: 2),
            IconButton(
              key: const ValueKey('chat-schedule'),
              tooltip: 'Schedule it – pick when it goes',
              onPressed: _sending ? null : _schedule,
              icon: Icon(Icons.schedule, size: 22, color: t.textMuted),
              constraints: const BoxConstraints.tightFor(width: 40, height: 40),
              padding: EdgeInsets.zero,
            ),
          ] else
            const SizedBox(width: 6),
          GestureDetector(
            onTap: _sending ? null : _send,
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: _sending ? t.accent.withOpacity(0.4) : t.accent,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.arrow_upward, size: 20, color: t.onAccent),
            ),
          ),
        ],
      );

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 10),
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(top: BorderSide(color: t.hairline)),
      ),
      child: inputRow,
    );
  }
}

extension on _CommunityChatPanelState {
  // Where the box would be, for someone who is not signed in: they read
  // everything, and this is the one way to write.
  Widget _signInBar(DesignTokens t) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(top: BorderSide(color: t.hairline)),
      ),
      child: widget.onSignIn == null
          ? Text(
              'Sign in to write in the chat.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: MimiType.rowLine, color: t.textMuted, fontFamily: t.bodyFamily),
            )
          : Center(
              child: FilledButton.icon(
                key: const ValueKey('chat-sign-in'),
                onPressed: () => _signIn('chat'),
                style: FilledButton.styleFrom(
                  backgroundColor: t.accent,
                  foregroundColor: t.onAccent,
                  shape: const StadiumBorder(),
                ),
                icon: const Icon(Icons.login_rounded, size: 18),
                label: const Text('Sign in to write'),
              ),
            ),
    );
  }
}

/// Chat as a MODAL.
///
/// It WEARS THE EVENT – her rule, because a peach event whose chat opens Mimi
/// blue is two apps in one window. The caller hands the event's tokens and this
/// builds the Material theme around them the same way the event page does,
/// rather than inheriting one (the dialog is pushed on the navigator, above the
/// widget that owns the event's theme).
///
/// (A platformChrome switch wrapped it in Mimi blue instead. Its only caller,
/// the guest page, never turned it off, so guest chat opened Mimi blue against
/// that rule – CLEANUP-PLAN §9 row 25. No platform surface opens this dialog.)
Future<void> showCommunityChatDialog({
  required BuildContext context,
  required BuildChannelService channel,
  required DesignTokens tokens,
  required int currentUserId,
  String? currentMemberKey,
  VoidCallback? onSignIn,
}) {
  return showDialog(
    context: context,
    builder: (ctx) {
      final h = MediaQuery.sizeOf(ctx).height;
      final dialog = Dialog(
        clipBehavior: Clip.antiAlias,
        insetPadding: const EdgeInsets.symmetric(
          horizontal: 20,
          vertical: 32,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        child: SizedBox(
          width: 400,
          height: h * 0.62 > 520 ? 520 : h * 0.62,
          child: CommunityChatPanel(
            channel: channel,
            tokens: tokens,
            currentUserId: currentUserId,
            currentMemberKey: currentMemberKey ?? channel.memberKey,
            onClose: () => Navigator.pop(ctx),
            // Signing in leaves the chat: the dialog closes first.
            onSignIn: onSignIn == null
                ? null
                : () {
                    Navigator.pop(ctx);
                    onSignIn();
                  },
          ),
        ),
      );

      return Theme(
        data: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(
            seedColor: tokens.accent,
            brightness: tokens.brightness,
          ),
          scaffoldBackgroundColor: tokens.bg,
        ),
        child: dialog,
      );
    },
  );
}
