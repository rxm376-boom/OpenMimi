// THE MEMORY DOOR (PUBLIC-MEMORIES-PLAN, Sep 18 2026).
//
// Once an event has happened, its link follows the MEMORY for somebody who
// was not there, never the PAGE: the page's own gallery holds every guest's
// photos, and a link in a group chat is not an invitation to strangers for
// ever. The join says so with "memory_only", and this is what they get
// instead:
//
//   * a PUBLIC memory, when the host let it be one – the same MemoryScreen
//     a memory is always drawn in, narrowed by the server to what a stranger
//     may see (no names, only photos their owners shared, no door into the
//     event);
//   * otherwise one calm line: the memory is kept for the people who went.
//
// Either way, somebody who WENT but never RSVP'd – the one person the link
// cannot tell from a stranger – asks the host from here (`request_join`, the
// same request the invite-only landing sends). A guest signs in first: a
// request carries a name.
//
// Fetched over plain HTTP by the share token the address already handed
// over, because an account-less guest has no user channel to ask. Signed-in
// viewers opening a memory off a profile or an alert go through
// `openPublicMemory`, which asks the user channel by id instead.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
import '../services/user_channel_service.dart';
import '../snackbar_ext.dart';
import '../ui/memory_screen.dart';
import 'mimi_loading.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// The public memory behind a share token, or null when there is none to show.
Future<Map<String, dynamic>?> fetchPublicMemory(String token) async {
  if (token.isEmpty) return null;
  try {
    final uri = Uri.parse('${Config.apiBase}/public/memory/${Uri.encodeComponent(token)}');
    final resp = await http.get(uri).timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) return null;
    final body = jsonDecode(resp.body);
    final memory = body is Map ? body['memory'] : null;
    return memory is Map ? Map<String, dynamic>.from(memory) : null;
  } catch (e) {
    debugPrint('public memory fetch error: $e');
    return null;
  }
}

/// Open a public memory for a signed-in viewer who was not there – off a
/// profile ([door] `profile`) or a friend's alert (`alert`).
Future<void> openPublicMemory(
  BuildContext context,
  UserChannelService svc,
  int buildId, {
  String door = 'profile',
}) async {
  final nav = Navigator.of(context, rootNavigator: true);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final memory = await svc.publicMemory(buildId, door: door);
  if (memory == null) {
    messenger?.showSnackBarCapped(
      const SnackBar(content: Text("That memory isn't shared any more.")),
    );
    return;
  }
  await nav.push(
    MaterialPageRoute(
      builder: (_) => HouseScope(child: MemoryScreen(memory: memory, onOpenEvent: () {})),
    ),
  );
}

/// What the join's "memory_only" refusal draws, from either screen.
class MemoryDoorScreen extends StatefulWidget {
  const MemoryDoorScreen({
    super.key,
    required this.shareToken,
    required this.available,
    this.onBack,
    this.askToJoin,
    this.onSignIn,
  });

  /// The key the address handed over; empty when the screen has none.
  final String shareToken;

  /// Whether the server said a public memory is waiting.
  final bool available;

  /// Defaults to popping the route.
  final VoidCallback? onBack;

  /// A signed-in viewer's "I went – ask the host". Absent for a guest.
  final Future<void> Function()? askToJoin;

  /// A guest's way to that ask: sign in first.
  final VoidCallback? onSignIn;

  @override
  State<MemoryDoorScreen> createState() => _MemoryDoorScreenState();
}

class _MemoryDoorScreenState extends State<MemoryDoorScreen> {
  Map<String, dynamic>? _memory;
  bool _asked = false;
  late bool _loading = widget.available && widget.shareToken.isNotEmpty;

  @override
  void initState() {
    super.initState();
    if (_loading) _load();
  }

  Future<void> _load() async {
    final memory = await fetchPublicMemory(widget.shareToken);
    if (!mounted) return;
    setState(() {
      _memory = memory;
      _loading = false;
    });
  }

  void _back() {
    if (widget.onBack != null) {
      widget.onBack!();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const MimiLoading(message: 'Opening...');

    final memory = _memory;
    if (memory != null) {
      return MemoryScreen(memory: memory, onOpenEvent: () {}, onAskToJoin: widget.askToJoin, onSignIn: widget.onSignIn);
    }

    return MimiScreen(
      title: '',
      onBack: _back,
      // Scrolls, so the words and both buttons fit at the largest text size.
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(32, 16, 32, 64),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const MimiIconDot(Icons.photo_album_outlined, size: 56),
              const SizedBox(height: 16),
              Text(
                'This event has happened',
                textAlign: TextAlign.center,
                style: roleStyle(TextRole.section, house: context.house),
              ),
              const SizedBox(height: 6),
              Text(
                'Its memory is kept for the people who went.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: MimiType.body, color: context.house.muted, height: 1.4),
              ),
              const SizedBox(height: 20),
              if (widget.askToJoin != null) ...[
                MimiPill(
                  label: _asked ? 'Asked – the host will see your name' : 'I went – ask the host to let me in',
                  onPressed: _asked
                      ? null
                      : () async {
                          setState(() => _asked = true);
                          try {
                            await widget.askToJoin!();
                          } catch (_) {
                            // Best-effort; the button settles either way.
                          }
                        },
                ),
              ] else if (widget.onSignIn != null)
                MimiPill(label: 'I went – sign in to ask the host', onPressed: widget.onSignIn),
              // No second Back here: the screen's own back button is it
              // (WALK-LOG journey 6 – the door had two).
            ],
          ),
        ),
      ),
    );
  }
}
