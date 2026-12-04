import 'package:flutter/material.dart';

import 'mimi_ui.dart';
import 'house_palette.dart';

/// WHAT SOMEBODY TAKEN OFF AN EVENT SEES.
///
/// A host removed them — with or without letting them back — while the page
/// was open, or the join was refused for that reason. The server sends one
/// calm line for both ("You're no longer on this event.") and this screen
/// shows exactly that: no lock, no red, no ask-to-join button, and never a
/// word about which kind of removal it was.
///
/// Platform chrome, not the event's: the person is outside the event now.
class EventRemovedScreen extends StatelessWidget {
  const EventRemovedScreen({super.key, required this.message, this.onBack});

  /// The server's line. Falls back to the same words.
  final String? message;

  /// Defaults to popping the route.
  final VoidCallback? onBack;

  static const fallback = "You're no longer on this event.";

  @override
  Widget build(BuildContext context) {
    final line = (message == null || message!.trim().isEmpty) ? fallback : message!;
    void back() {
      if (onBack != null) {
        onBack!();
      } else {
        Navigator.of(context).maybePop();
      }
    }

    return MimiScreen(
      title: '',
      onBack: back,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 64),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const MimiIconDot(Icons.event_busy_outlined, size: 56),
              const SizedBox(height: 16),
              Text(
                line,
                textAlign: TextAlign.center,
                style: roleStyle(TextRole.section, house: context.house),
              ),
              const SizedBox(height: 20),
              MimiPill(label: 'Back', onPressed: back),
            ],
          ),
        ),
      ),
    );
  }
}
