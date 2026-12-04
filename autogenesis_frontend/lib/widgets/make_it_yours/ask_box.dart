// lib/widgets/make_it_yours/ask_box.dart
//
// ONE-PANEL-PLAN §1 – THE ASK BOX. Since Sep 29 2026 (owner) it is one line
// pinned at the FOOT of Make it yours, like a chat box, under whichever side
// (Details · Design) is showing – the two doors side by side on every
// screen. Its suggestions stand ABOVE it, and only while the host is in it
// ([atFoot]), so the first screen opens on the event's own settings.
//
// (Before: on top of Make it yours' first screen.)
//
// It was edit mode's composer, behind a Manual/Ask switch that made the host
// pick a door before they knew what they wanted. Now the panel's first
// screen IS both doors: this box on top (ask Mimi, in your own words), the
// rows under it (change it yourself). Everything it asks for lands in the
// draft like any other edit and waits for Save.
//
// What it keeps from the composer: the rotating hints (the field teaches what
// can be asked while it is empty), a request handed in from elsewhere
// (a palette tile Mimi builds, an idea's "Add it"), the picture that rides
// with the request, the voice button, and a send that is a spinner while the
// event is being changed.
//
// "Point at a problem" is not offered (owner, Sep 26 2026: "its not used at
// all really"); its plumbing stays in the event screen, unreached.
//
// AI-DOOR audit (owner, Sep 29 2026). Three things the box never showed:
//   * WHICH BLOCK an ask is about. "Ask Mimi to change …" on a block used to
//     pin the next ask invisibly (and a snackbar pointed at an edit bar that
//     no longer exists); the pin is a chip over the field now, with its ×.
//   * WHAT HAPPENED. One reply per ask, from the server, stands over the
//     field until the next ask or its ×: what changed and where, what waits
//     for Save, what is on its way, why nothing happened – with Undo for
//     exactly that change, and "Ask on the desk" for the part that is the
//     desk's (people, messages, questions).
//   * THE NEXT ASK. The box no longer locks while Mimi works: an ask typed
//     meanwhile is sent at once and waits its turn on the server (one
//     event's asks run in order, and survive the app closing), listed over
//     the field with its × to withdraw it.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../renderer/design_tokens.dart';
import '../../services/user_channel_service.dart';
import '../../snackbar_ext.dart';
import '../event_panel.dart';
import '../mimi_star.dart';
import '../mimi_ui.dart';
import '../voice_input_button.dart';
import '../house_palette.dart';

class AskBox extends StatefulWidget {
  const AskBox({
    super.key,
    required this.userChannelSvc,
    required this.buildId,
    required this.tokens,
    required this.onSend,
    required this.onAttach,
    this.attachments = const [],
    this.onRemoveAttachment,
    this.suggestions = const [],
    this.prefill,
    this.onPrefillConsumed,
    this.tries = 2,
    this.atFoot = false,
    this.lead,
    this.pin,
    this.onUnpin,
    this.reply,
    this.onUndo,
    this.onDesk,
    this.onDismissReply,
    this.waiting = const [],
    this.onDropWaiting,
  });

  /// The block the next ask is about ("the bring list"), or null.
  final String? pin;
  final VoidCallback? onUnpin;

  /// The last ask's reply (the server's `ask_reply`): `lines`, `status`,
  /// `undo`, `facts_wait`, `desk`. Null: nothing to say.
  final Map<String, dynamic>? reply;
  final VoidCallback? onUndo;

  /// "Ask on the desk" – the reply's part that is the desk's, in the host's
  /// words.
  final void Function(String words)? onDesk;
  final VoidCallback? onDismissReply;

  /// Asks typed while Mimi was working, waiting their turn, oldest first.
  final List<String> waiting;
  final void Function(int index)? onDropWaiting;

  /// Whose "the event is being changed" flag locks the box.
  final UserChannelService userChannelSvc;
  final int buildId;

  /// The event's palette (the box sits on the panel's surface).
  final DesignTokens tokens;

  /// Sends a request; throws with the words to show when it could not.
  final Future<void> Function(String prompt, String? suggestionText) onSend;

  /// Picks a picture to go with the next request.
  final VoidCallback onAttach;

  /// What the next request carries, shown as chips over the field.
  final List<Map<String, dynamic>> attachments;
  final void Function(int index)? onRemoveAttachment;

  /// Mimi's suggestions for this event (the edit model's own, else starters):
  /// the field cycles through them and the first [tries] stand under it.
  final List<String> suggestions;
  final int tries;

  /// Pinned at the panel's foot: the suggestions stand above the field and
  /// show only while the host is in it.
  final bool atFoot;

  /// The field's first hint, before the suggestions take turns ("Ask Mimi
  /// about the design…"). Null: the general one.
  final String? lead;

  /// A request handed in from elsewhere: applied once, then consumed.
  final String? prefill;
  final VoidCallback? onPrefillConsumed;

  @override
  State<AskBox> createState() => _AskBoxState();
}

class _AskBoxState extends State<AskBox> {
  final TextEditingController _ctrl = TextEditingController();
  final FocusNode _focus = FocusNode();
  bool _sending = false;

  // The suggestion this request came from, for origin telemetry. Cleared
  // when the field is emptied so a from-scratch request isn't miscredited.
  String? _activeSuggestion;

  int _hintIndex = 0;
  Timer? _hintTimer;

  // What the Design side can be asked for when Mimi has no ideas of her own
  // yet – one of each lane: the look, the words, the artwork, an add.
  static const _fallbackHints = [
    'Make it feel autumnal',
    'Rewrite the words to sound warmer',
    'New artwork with pumpkins',
    'Add a photo wall',
  ];

  List<String> get _ideas => widget.suggestions.isNotEmpty ? widget.suggestions : _fallbackHints;

  List<String> get _hints => [widget.lead ?? 'Describe a change, or ask for something new…', ..._ideas];

  void _onFocus() {
    if (mounted && widget.atFoot) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
    _applyPrefill();
    _hintTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!mounted) return;
      if (_ctrl.text.isEmpty) setState(() => _hintIndex++);
    });
  }

  @override
  void didUpdateWidget(covariant AskBox old) {
    super.didUpdateWidget(old);
    if (widget.prefill != old.prefill) _applyPrefill();
  }

  @override
  void dispose() {
    _hintTimer?.cancel();
    _ctrl.dispose();
    _focus.removeListener(_onFocus);
    _focus.dispose();
    super.dispose();
  }

  // Fill the field with the handed-in request (editable, never auto-sent)
  // and tag its origin for the discovery funnel.
  void _applyPrefill() {
    final p = widget.prefill;
    if (p == null || p.isEmpty) return;
    _ctrl.text = p;
    _ctrl.selection = TextSelection.collapsed(offset: p.length);
    _activeSuggestion = 'assistant:$p';
    _focus.requestFocus();
    // Consumed AFTER this frame (a setState-in-build guard), so a rebuild
    // doesn't re-apply it over the host's edits.
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onPrefillConsumed?.call());
  }

  Future<void> _submit() async {
    if (_sending) return;
    final text = _ctrl.text.trim();
    if (text.isEmpty) return;
    setState(() => _sending = true);
    try {
      await widget.onSend(text, _activeSuggestion);
      _ctrl.clear();
      _activeSuggestion = null;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBarCapped(
          SnackBar(content: Text(e.toString().replaceAll('Exception: ', '')), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _try(String idea) {
    setState(() {
      _ctrl.text = idea;
      _ctrl.selection = TextSelection.collapsed(offset: idea.length);
      _activeSuggestion = idea;
    });
    _focus.requestFocus();
  }

  // THE REPLY: what the last ask did, in the server's words, and the one or
  // two things to do about it.
  Widget _replyCard(BuildContext context, DesignTokens t, Map<String, dynamic> reply) {
    final lines = (reply['lines'] is List ? reply['lines'] as List : const [])
        .map((l) => '$l'.trim())
        .where((l) => l.isNotEmpty)
        .take(4)
        .toList();
    final failed = reply['status'] == 'declined' || reply['status'] == 'failed';
    final desk = '${reply['desk'] ?? ''}'.trim();
    final waits = !failed && (reply['undo'] == true || reply['facts_wait'] == true);
    final line = roleStyle(TextRole.rowLine, tokens: t, color: failed ? t.textMuted : t.text, house: context.house);
    final note = roleStyle(TextRole.caption, tokens: t, color: t.textMuted, house: context.house);
    return Container(
      key: const ValueKey('ask-reply'),
      padding: const EdgeInsets.fromLTRB(12, 10, 2, 4),
      decoration: BoxDecoration(
        color: eventPanelCardColor(t, house: context.house),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: eventPanelHairline(t, house: context.house)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: MimiStar(size: 18, motion: false),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final l in lines) Text(l, style: line),
                if (lines.isEmpty && desk.isEmpty) Text('Done.', style: line),
                if (waits) Text('It waits in your edits until you save.', style: note),
                if (desk.isNotEmpty) Text('\u201c$desk\u201d is one for the desk.', style: line),
                Wrap(
                  spacing: 2,
                  children: [
                    if (reply['undo'] == true && widget.onUndo != null)
                      TextButton(
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact, foregroundColor: t.accent),
                        onPressed: widget.onUndo,
                        child: const Text('Undo'),
                      ),
                    if (desk.isNotEmpty && widget.onDesk != null)
                      TextButton(
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact, foregroundColor: t.accent),
                        onPressed: () => widget.onDesk!(desk),
                        child: const Text('Ask on the desk'),
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (widget.onDismissReply != null)
            IconButton(
              tooltip: 'Close',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close_rounded, size: 16, color: t.textMuted),
              onPressed: widget.onDismissReply,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    return ListenableBuilder(
      listenable: widget.userChannelSvc,
      builder: (context, _) {
        final busy = widget.userChannelSvc.evolvingBuilds.containsKey(widget.buildId);
        // Only the send itself holds the field: while Mimi works on one ask
        // the host can type the next, which waits its turn.
        final locked = _sending;
        final hints = _hints;
        // The suggestions. At the foot they count as part of the field
        // (TextFieldTapRegion), so tapping one does not blur it away first.
        final showTries = widget.tries > 0 && (!widget.atFoot || _focus.hasFocus || _ctrl.text.isNotEmpty);
        final tries = TextFieldTapRegion(
          child: Wrap(
            key: const ValueKey('ask-tries'),
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final idea in _ideas.take(widget.tries))
                ActionChip(
                  label: Text(idea, style: roleStyle(TextRole.rowLine, tokens: t, color: eventPanelInk(t, house: context.house), house: context.house)),
                  backgroundColor: eventPanelGround(t, house: context.house),
                  side: BorderSide.none,
                  shape: const StadiumBorder(),
                  visualDensity: VisualDensity.compact,
                  onPressed: locked ? null : () => _try(idea),
                ),
            ],
          ),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // The reply, the asks waiting their turn and the pin: bounded, so
            // a long reply at the largest text scrolls inside the foot rather
            // than pushing the field off the screen.
            if (widget.reply != null || widget.waiting.isNotEmpty || widget.pin != null)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.3),
                child: SingleChildScrollView(
                  reverse: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                    if (widget.reply != null) ...[_replyCard(context, t, widget.reply!), const SizedBox(height: 8)],
                    for (var i = 0; i < widget.waiting.length; i++)
                      Padding(
                        key: ValueKey('ask-waiting-$i'),
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(
                          children: [
                            Icon(Icons.schedule_rounded, size: 14, color: t.textMuted),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'Next: ${widget.waiting[i]}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: roleStyle(TextRole.caption, tokens: t, color: t.textMuted, house: context.house),
                              ),
                            ),
                            if (widget.onDropWaiting != null)
                              IconButton(
                                tooltip: 'Don\'t ask this',
                                visualDensity: VisualDensity.compact,
                                icon: Icon(Icons.close_rounded, size: 16, color: t.textMuted),
                                onPressed: () => widget.onDropWaiting!(i),
                              ),
                          ],
                        ),
                      ),
                    if (widget.pin != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: InputChip(
                            key: const ValueKey('ask-pin'),
                            avatar: Icon(Icons.ads_click_rounded, size: 16, color: t.accent),
                            label: Text('About ${widget.pin}', style: roleStyle(TextRole.caption, tokens: t, color: t.text, house: context.house)),
                            visualDensity: VisualDensity.compact,
                            deleteButtonTooltipMessage: 'Not about this block',
                            onDeleted: widget.onUnpin,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (widget.atFoot && showTries) ...[tries, const SizedBox(height: 8)],
            if (widget.attachments.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (var i = 0; i < widget.attachments.length; i++)
                      InputChip(
                        avatar: Icon(
                          widget.attachments[i]['kind'] == 'image' ? Icons.image_outlined : Icons.attach_file,
                          size: 16,
                        ),
                        label: Text('${widget.attachments[i]['name'] ?? 'Attached'}', style: roleStyle(TextRole.caption, tokens: t, color: t.text, house: context.house)),
                        visualDensity: VisualDensity.compact,
                        onDeleted: locked || widget.onRemoveAttachment == null ? null : () => widget.onRemoveAttachment!(i),
                      ),
                  ],
                ),
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: _ctrl,
                    focusNode: _focus,
                    enabled: !locked,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _submit(),
                    onChanged: (v) {
                      if (v.isEmpty) _activeSuggestion = null;
                    },
                    style: TextStyle(color: t.textStrong),
                    decoration: InputDecoration(
                      hintText: busy ? 'Mimi is on it – ask for the next thing…' : hints[_hintIndex % hints.length],
                      hintStyle: TextStyle(color: t.textFaint),
                      isDense: true,
                      filled: true,
                      fillColor: eventPanelCardColor(t, house: context.house),
                      contentPadding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide(color: eventPanelHairline(t, house: context.house)),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide(color: eventPanelHairline(t, house: context.house)),
                      ),
                      // Attach and the voice button sit INSIDE the field, so the
                      // box is one line on a device: what rides with the
                      // request, and saying it instead of typing it.
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Add a picture to your request',
                            visualDensity: VisualDensity.compact,
                            icon: Icon(Icons.add_photo_alternate_outlined, size: 20, color: t.textMuted),
                            onPressed: locked ? null : widget.onAttach,
                          ),
                          VoiceInputButton(controller: _ctrl),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 44,
                  height: 44,
                  // The ask's send, in the EVENT's accent like every button
                  // inside it (owner, Sep 27 2026) – the sky blue was the
                  // brand's. Mimi's own sky is her star's disc, nothing else.
                  child: locked || (busy && _ctrl.text.isEmpty)
                      ? Center(
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2.4, color: t.accent),
                          ),
                        )
                      : Material(
                          color: t.accent,
                          shape: const CircleBorder(),
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: _submit,
                            child: Tooltip(
                              message: 'Ask Mimi',
                              child: Icon(Icons.arrow_upward_rounded, color: t.onAccent, size: 22),
                            ),
                          ),
                        ),
                ),
              ],
            ),
            if (!widget.atFoot && showTries) ...[
              const SizedBox(height: 8),
              tries,
            ],
          ],
        );
      },
    );
  }
}
