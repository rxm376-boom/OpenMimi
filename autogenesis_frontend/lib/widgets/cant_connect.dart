// lib/widgets/cant_connect.dart
//
// UX-AUDIT H3 — "WE COULDN'T REACH IT" IS NOT "YOU'RE NOT ALLOWED IN".
//
// A guest who opened an event link on one bar of signal used to be told the
// event was private (the guest screen) or that there was no event at the link
// at all (the two resolvers), and was sent to sign in. The guest most likely
// to hit a timeout is the one standing outside the venue.
//
// So a failure nobody chose reads as what it is, offers "Try again", and keeps
// trying by itself — backing off to half a minute — so the event opens the
// moment the connection is back, without a tap. The three screens a link can
// fail on share this one view and the one retry loop behind it. The screen
// stays up WHILE a retry runs (no spinner flashing every few seconds); the
// owner swaps it out when one works.

import 'dart:async';

import 'package:flutter/material.dart';

class CantConnectScreen extends StatefulWidget {
  const CantConnectScreen({
    super.key,
    required this.onRetry,
    this.attempt = 0,
    this.retrying = false,
    this.onBack,
  });

  /// Try again now — from the button, and from the quiet retry.
  final VoidCallback onRetry;

  /// How many retries have failed so far; the next quiet one waits longer.
  final int attempt;

  /// A retry is in flight: the button shows it and the timer waits.
  final bool retrying;

  /// Where back goes, when the screen was opened FROM somewhere (an event
  /// opened from home or Memories). A link's first screen has nowhere to go.
  final VoidCallback? onBack;

  /// Seconds before the quiet retry after [attempt] failures: 4, 8, 16, 30…
  static int delayFor(int attempt) => (4 << attempt.clamp(0, 3)).clamp(4, 30);

  @override
  State<CantConnectScreen> createState() => _CantConnectScreenState();
}

class _CantConnectScreenState extends State<CantConnectScreen> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _arm();
  }

  @override
  void didUpdateWidget(CantConnectScreen old) {
    super.didUpdateWidget(old);
    // A retry just came back without success: wait, then go round again.
    if (old.retrying && !widget.retrying) _arm();
  }

  void _arm() {
    _timer?.cancel();
    _timer = Timer(Duration(seconds: CantConnectScreen.delayFor(widget.attempt)), () {
      if (mounted && !widget.retrying) widget.onRetry();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: widget.onBack == null
          ? null
          : AppBar(leading: BackButton(onPressed: widget.onBack)),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.wifi_off, size: 48, color: scheme.outline),
              const SizedBox(height: 12),
              Text(
                "Can't reach the event right now",
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 6),
              Text(
                "Check your connection – we'll keep trying, and it opens as soon as it can.",
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                icon: widget.retrying
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh),
                label: Text(widget.retrying ? 'Trying…' : 'Try again'),
                onPressed: widget.retrying
                    ? null
                    : () {
                        _timer?.cancel();
                        widget.onRetry();
                      },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
