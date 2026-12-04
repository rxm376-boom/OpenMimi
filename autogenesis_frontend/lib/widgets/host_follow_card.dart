// lib/widgets/host_follow_card.dart
//
// UX-AUDIT-6 H1 – "HEAR ABOUT <HOST>'S NEXT EVENTS", the guest's half of
// carrying one event's people to the next. A wine bar's tasting crowd is its
// trivia night's crowd; a guest who loved October had no way to say "tell me
// about their next one", and the waitlist was promised a follow-up nothing
// delivered.
//
// Shown to somebody who is not a host, at the two moments it means something:
// the event is over (they came, and liked it), or they are waiting for a spot
// (the keenest people of all). The server says whether it is available at
// all – it needs an address the event already holds for this viewer – and
// what the host is called. Following sends one email when the host puts a new
// event on their public page; every one of those emails can stop it.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';

/// Should [svc]'s viewer be offered the card? Over, or waiting for a spot –
/// and never a host.
bool hostFollowMoment(BuildChannelService svc) {
  if (svc.isHost) return false;
  final rsvp = svc.rsvp;
  if (rsvp == null) return false;
  final reason = '${rsvp['closed_reason'] ?? ''}';
  if (reason == 'over' || reason == 'ended') return true;
  final wl = rsvp['waitlist'];
  return wl is Map && wl['mine'] is Map;
}

/// Which door the follow came through, for the server's own record.
String hostFollowDoor(BuildChannelService svc) {
  final wl = svc.rsvp?['waitlist'];
  return wl is Map && wl['mine'] is Map ? 'waitlist' : 'event';
}

class HostFollowCard extends StatefulWidget {
  const HostFollowCard({super.key, required this.svc, required this.tokens});

  final BuildChannelService svc;
  final DesignTokens tokens;

  @override
  State<HostFollowCard> createState() => _HostFollowCardState();
}

class _HostFollowCardState extends State<HostFollowCard> {
  Map<String, dynamic>? _state;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = await widget.svc.hostFollowState();
    if (mounted) setState(() => _state = s);
  }

  Future<void> _set(bool on) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final s = await widget.svc.setHostFollow(on, door: hostFollowDoor(widget.svc));
      if (!mounted) return;
      setState(() {
        _state = s;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$e'.replaceFirst('Exception: ', ''))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _state;
    // Nothing to offer: still loading, not available to this viewer (no
    // address on the event), or the read failed. Never a hole or a spinner –
    // the card is an offer, not part of the event.
    if (s == null || s['available'] != true) return const SizedBox.shrink();
    final tok = widget.tokens;
    final host = '${s['host'] ?? ''}'.trim();
    final who = host.isEmpty ? 'the host' : host;
    final following = s['following'] == true;
    // An address the guest typed themselves follows only once its owner says
    // yes from the email the server just sent.
    final pending = !following && s['pending'] == true;

    if (pending) {
      return Container(
        key: const ValueKey('host-follow-card'),
        margin: EdgeInsets.fromLTRB(16, tok.space('relaxed'), 16, tok.space('relaxed')),
        padding: tok.pad('relaxed'),
        decoration: BoxDecoration(
          color: tok.surface,
          borderRadius: tok.brFor('card'),
          border: Border.all(color: tok.border),
        ),
        child: Row(
          children: [
            Icon(Icons.mark_email_unread_outlined, size: 18, color: tok.textMuted),
            SizedBox(width: tok.space('tight')),
            Expanded(
              child: Text(
                'Check your email – tap the link there to hear about $who\'s next events.',
                style: tok.bodyStyle('sm'),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      key: const ValueKey('host-follow-card'),
      margin: EdgeInsets.fromLTRB(16, tok.space('relaxed'), 16, tok.space('relaxed')),
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.surface,
        borderRadius: tok.brFor('card'),
        border: Border.all(color: tok.border),
      ),
      child: following
          ? Row(
              children: [
                Icon(Icons.notifications_active_outlined, size: 18, color: tok.textMuted),
                SizedBox(width: tok.space('tight')),
                Expanded(
                  child: Text(
                    "You'll hear about $who's next events.",
                    style: tok.bodyStyle('sm'),
                  ),
                ),
                TextButton(
                  onPressed: _busy ? null : () => _set(false),
                  child: const Text('Stop'),
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text("Hear about $who's next events", style: tok.bodyStyle('md', weight: 'semibold')),
                SizedBox(height: tok.space('xtight')),
                Text(
                  'One email when there\'s a new one. Stop any time.',
                  style: tok.bodyStyle('sm', color: tok.textMuted),
                ),
                SizedBox(height: tok.space('tight')),
                FilledButton(
                  onPressed: _busy ? null : () => _set(true),
                  child: const Text('Tell me'),
                ),
              ],
            ),
    );
  }
}
