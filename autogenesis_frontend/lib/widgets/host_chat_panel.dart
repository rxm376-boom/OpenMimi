// lib/widgets/host_chat_panel.dart
//
// THE CO-HOSTS CHAT (owner, Sep 25 2026) – the hosting team's own room, the
// tab beside Everyone in Messages. There once the team is at least two people,
// the owner included; the server decides that and keeps it from every guest
// (Autogenesis.HostChat).
//
// Drawn like the group chat – your bubbles on the right in the event's accent,
// the others' on the left with a name under them – and deliberately less: no
// Mimi in it, no "To" picker, no reports. Hold your own message to correct it
// or take it back.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import 'mimi_ui.dart';

class HostChatPanel extends StatefulWidget {
  const HostChatPanel({super.key, required this.channel, required this.tokens, this.active = true, this.header});

  final BuildChannelService channel;
  final DesignTokens tokens;

  /// Drawn where the room's history starts (the team, in the Co-hosts tab)
  /// and scrolled with it.
  final Widget? header;

  /// Is this the tab on screen? The tabs stay mounted behind one another (so
  /// a half-typed line survives a switch), and only the one being looked at
  /// reads what arrives.
  final bool active;

  @override
  State<HostChatPanel> createState() => _HostChatPanelState();
}

class _HostChatPanelState extends State<HostChatPanel> {
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.channel.hostChatViewing = widget.active;
    widget.channel.loadHostChat().then((err) {
      if (!mounted) return;
      setState(() => _error = err);
      if (widget.active) widget.channel.markHostChatRead();
    });
  }

  @override
  void didUpdateWidget(HostChatPanel old) {
    super.didUpdateWidget(old);
    if (old.active == widget.active) return;
    widget.channel.hostChatViewing = widget.active;
    if (widget.active) widget.channel.markHostChatRead();
  }

  @override
  void dispose() {
    widget.channel.hostChatViewing = false;
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    final err = await widget.channel.sendHostChat(text);
    if (!mounted) return;
    setState(() => _sending = false);
    if (err == null) {
      _input.clear();
    } else {
      _say(err);
    }
  }

  void _say(String line) =>
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(line)));

  Future<void> _actions(Map<String, dynamic> msg) async {
    final id = (msg['id'] as num?)?.toInt();
    if (id == null) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const ValueKey('host-chat-edit'),
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Edit'),
              onTap: () => Navigator.of(sheet).pop('edit'),
            ),
            ListTile(
              key: const ValueKey('host-chat-delete'),
              leading: const Icon(Icons.delete_outline),
              title: const Text('Delete'),
              onTap: () => Navigator.of(sheet).pop('delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'delete') {
      final err = await widget.channel.deleteHostChat(id);
      if (err != null) _say(err);
      return;
    }
    final edit = TextEditingController(text: '${msg['body'] ?? ''}');
    final words = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Edit message'),
        content: TextField(controller: edit, autofocus: true, minLines: 1, maxLines: 5),
        actions: [
          TextButton(onPressed: () => Navigator.of(d).pop(), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(d).pop(edit.text), child: const Text('Save')),
        ],
      ),
    );
    edit.dispose();
    if (words == null || words.trim().isEmpty || !mounted) return;
    final err = await widget.channel.editHostChat(id, words.trim());
    if (err != null) _say(err);
  }

  static String _time(String? iso) {
    final dt = DateTime.tryParse(iso ?? '')?.toLocal();
    if (dt == null) return '';
    final h = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m ${dt.hour < 12 ? 'AM' : 'PM'}';
  }

  Widget _bubble(DesignTokens t, Map<String, dynamic> msg) {
    final mine = msg['user_id'] != null && '${msg['user_id']}' == widget.channel.memberKey;
    final edited = '${msg['edited_at'] ?? ''}'.isNotEmpty;
    final time = _time(msg['at']?.toString());
    final meta = [
      if (!mine) '${msg['name'] ?? 'A host'}',
      if (time.isNotEmpty) time,
      if (edited) 'edited',
    ].join(' · ');

    Widget bubble = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      constraints: const BoxConstraints(maxWidth: 360),
      decoration: BoxDecoration(
        color: mine ? t.accent : t.surfaceInset,
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(14),
          topRight: const Radius.circular(14),
          bottomLeft: Radius.circular(mine ? 14 : 4),
          bottomRight: Radius.circular(mine ? 4 : 14),
        ),
      ),
      child: Text(
        '${msg['body'] ?? ''}',
        style: TextStyle(color: mine ? t.onAccent : t.textStrong, fontSize: MimiType.body, fontFamily: t.bodyFamily),
      ),
    );
    if (mine) bubble = GestureDetector(onLongPress: () => _actions(msg), child: bubble);

    return Padding(
      key: ValueKey('host-chat-${msg['id']}'),
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          bubble,
          if (meta.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 3, left: 4, right: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(meta, style: TextStyle(fontSize: MimiType.micro, color: t.textFaint, fontFamily: t.bodyFamily)),
                  // The hold made visible, for a mouse, a keyboard and a
                  // screen reader – your own messages only.
                  if (mine)
                    InkWell(
                      onTap: () => _actions(msg),
                      child: Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: Icon(Icons.more_horiz, size: 14, color: t.textFaint, semanticLabel: 'Message options'),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _composer(DesignTokens t) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 10),
      decoration: BoxDecoration(color: t.surface, border: Border(top: BorderSide(color: t.hairline))),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('host-chat-input'),
              controller: _input,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _send(),
              style: TextStyle(fontSize: MimiType.body, fontFamily: t.bodyFamily),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Message the hosts…',
                hintStyle: TextStyle(color: t.textFaint),
                filled: true,
                fillColor: t.surfaceInset,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide.none),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Semantics(
            button: true,
            label: 'Send',
            child: GestureDetector(
              key: const ValueKey('host-chat-send'),
              onTap: _sending ? null : _send,
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: _sending ? t.accent.withValues(alpha: 0.4) : t.accent,
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.arrow_upward, size: 20, color: t.onAccent),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    return ListenableBuilder(
      listenable: widget.channel,
      builder: (context, _) {
        final msgs = widget.channel.hostChatMessages;
        final header = widget.header;
        final Widget body;
        if (msgs == null || msgs.isEmpty) {
          final note = msgs == null
              ? (_error == null
                  ? const CircularProgressIndicator(strokeWidth: 2)
                  : Text(_error!, style: TextStyle(color: t.textMuted)))
              : Text(
                  'Just the hosts. Guests never see this – plan the details here.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: MimiType.rowLine, height: 1.45, color: t.textMuted, fontFamily: t.bodyFamily),
                );
          body = header == null
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: note))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
                  children: [header, Padding(padding: const EdgeInsets.all(24), child: Center(child: note))],
                );
        } else {
          // Newest at the bottom, where the eye and the composer are; the
          // header, where the history starts, is the last item of the
          // reversed list.
          final extra = header == null ? 0 : 1;
          body = ListView.builder(
            controller: _scroll,
            reverse: true,
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
            itemCount: msgs.length + extra,
            itemBuilder: (_, i) => i == msgs.length
                ? Padding(padding: const EdgeInsets.only(bottom: 16), child: header)
                : _bubble(t, msgs[msgs.length - 1 - i]),
          );
        }
        return Column(children: [Expanded(child: body), _composer(t)]);
      },
    );
  }
}
