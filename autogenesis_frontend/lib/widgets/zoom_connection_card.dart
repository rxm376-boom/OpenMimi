// ZOOM (CALLS-PLAN §3.1, Sep 26 2026) – the host's own Zoom account, so Mimi
// can create an online event's meeting, see who joined, and put the call's
// recording on the Memories page.
//
// A SERVICE connection, never a login. Connecting opens Zoom's own consent
// page in the browser; Zoom sends the browser back to the app, and this card
// reads its status again whenever the app comes back to the front – so it is
// right by the time the host looks at it.

import 'package:flutter/material.dart';

import '../auth/auth_service.dart';
import '../services/open_external_url.dart';
import '../snackbar_ext.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

class ZoomConnectionCard extends StatefulWidget {
  const ZoomConnectionCard({super.key, this.showHeading = true});

  /// False on its own page in Profile settings, whose title names it.
  final bool showHeading;

  @override
  State<ZoomConnectionCard> createState() => _ZoomConnectionCardState();
}

class _ZoomConnectionCardState extends State<ZoomConnectionCard> with WidgetsBindingObserver {
  final _auth = AuthService();
  Map<String, dynamic>? _status;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    final s = await _auth.integrationStatus('zoom');
    if (mounted) setState(() => _status = s);
  }

  Future<void> _connect() async {
    setState(() => _busy = true);
    final r = await _auth.integrationStart('zoom');
    if (!mounted) return;
    setState(() => _busy = false);
    if (r.url != null) {
      await openExternalUrl(r.url!);
    } else {
      ScaffoldMessenger.of(context).showSnackBarCapped(SnackBar(content: Text(r.error ?? "Couldn't start connecting.")));
    }
  }

  Future<void> _disconnect() async {
    setState(() => _busy = true);
    final ok = await _auth.integrationDisconnect('zoom');
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBarCapped(
      SnackBar(content: Text(ok ? 'Zoom disconnected. Meetings Mimi made stay on Zoom.' : "Couldn't disconnect Zoom. Try again.")),
    );
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    final connected = s?['connected'] == true;
    final account = (s?['account'] ?? '').toString();

    return MimiCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.showHeading) ...[
            const MimiHeading('Zoom'),
            const SizedBox(height: 4),
          ],
          Text(
            connected
                ? 'Connected${account.isNotEmpty ? ' as $account' : ''}. Mimi can create an online event\'s meeting, see who joined, and add the recording to its Memories.'
                : 'Connect your Zoom account and Mimi can create an online event\'s meeting, see who joined, and add the recording to its Memories.',
            style: TextStyle(fontSize: MimiType.caption, color: context.house.muted),
          ),
          const SizedBox(height: 12),
          if (s == null)
            const SizedBox(height: 38, child: Align(alignment: Alignment.centerLeft, child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))))
          else if (connected)
            TextButton(
              onPressed: _busy ? null : _disconnect,
              child: const Text('Disconnect Zoom'),
            )
          else
            MimiPrimaryButton(
              label: 'Connect Zoom',
              icon: Icons.videocam_outlined,
              onPressed: _busy || s['configured'] == false ? null : _connect,
            ),
        ],
      ),
    );
  }
}
