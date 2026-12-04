// lib/snackbar_ext.dart
//
// THE HOUSE TOAST — every in-app snackbar, platform-wide, is drawn here as a
// cloud. `showSnackBarCapped` is the single funnel every call site already
// uses; the handful of long-lived progress snacks (evolve timer, video
// upload) call `mimiVoice(...)` directly with their own uncapped controller.
//
// ONLY MIMI'S OWN TOASTS WEAR HER FACE (owner, Sep 24 2026). Every toast used
// to pop out of a Mimi avatar, so with a face on it Mimi would have seemed to
// say "Your session expired" and "RSVP saved" – guests included. A caller
// whose words are about something Mimi did or will do passes `mimi:` a pose;
// every other toast is the same cloud with no one behind it.
//
// Mechanically this still rides ScaffoldMessenger's SnackBar machinery —
// queueing, swipe-dismiss, controllers, durations all keep working — the
// wrapper SnackBar is just transparent chrome around the cloud.
//
// The original GLOBAL SAFETY CAP survives unchanged: no capped toast lingers
// past [_maxVisible], no matter what duration it was built with.

import 'dart:async';
import 'package:flutter/material.dart';

import 'widgets/mimi_panel_theme.dart';
import 'widgets/mimi_star.dart';
import 'widgets/mimi_ui.dart';

const Duration _maxVisible = Duration(seconds: 5);

/// AN ERROR, IN WORDS A PERSON READS (Sep 29 2026). The channels throw
/// `Exception(<the server's sentence>)`, and some fifteen call sites show
/// `'$e'` – so hosts read "Exception: Only a host can…", and a timeout or a
/// type error came through as the Dart class name. The server's sentence is
/// kept; a runtime's own text becomes one plain line.
String plainError(Object? e) {
  var s = '${e ?? ''}'.trim();
  while (s.startsWith('Exception: ')) {
    s = s.substring('Exception: '.length).trim();
  }
  if (s.isEmpty || _runtimeText.hasMatch(s)) return "That didn't work – try again.";
  return s;
}

final _runtimeText = RegExp(
  r"^(Exception$|[A-Z][A-Za-z]*(Exception|Error)\b|Instance of |Null check|Bad state|type '|NoSuchMethod|RangeError|Invalid argument)",
);

extension CappedSnackBar on ScaffoldMessengerState {
  /// [mimi]: the pose of Mimi's face on a toast in her voice; null for all
  /// the rest.
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showSnackBarCapped(
    SnackBar snackBar, {
    MimiPose? mimi,
  }) {
    final controller = showSnackBar(mimiVoice(snackBar, mimi: mimi));
    // Close only THIS snackbar after the cap. Guarded: closing an already
    // dismissed controller is a no-op we never want to throw on.
    Timer(_maxVisible, () {
      try {
        controller.close();
      } catch (_) {}
    });
    return controller;
  }
}

/// Draw any [SnackBar] as the house cloud – with Mimi's face, in [mimi]'s
/// pose, only when the words are hers. The original's content, action and
/// duration are preserved; its backgroundColor is ABSORBED as a tone hint
/// (reds → danger accent, greens → success, ambers → warning) and never
/// painted. Use this directly (with plain showSnackBar) for long-lived
/// progress snacks that must outlive the cap and keep their own controller.
SnackBar mimiVoice(SnackBar original, {MimiPose? mimi}) {
  // Every toast passes here, so a raw error is cleaned once for all of them.
  final content = original.content;
  final raw = content is Text ? content.data : null;
  final plain = raw != null ? plainError(raw) : null;
  return SnackBar(
    content: _MimiCloudSnack(
      tone: _toneOf(original.backgroundColor),
      action: original.action,
      mimi: mimi,
      child: plain != null && plain != raw ? Text(plain, style: (content as Text).style) : content,
    ),
    // Transparent chrome: the cloud IS the visual. Elevation 0 so no ghost
    // panel paints behind it.
    backgroundColor: Colors.transparent,
    elevation: 0,
    behavior: SnackBarBehavior.floating,
    padding: EdgeInsets.zero,
    // A caller's own margin wins: one that knows something sits at the foot
    // (the device's Make it yours panel) lifts the cloud above it.
    margin: original.margin ?? const EdgeInsets.fromLTRB(12, 0, 12, 12),
    duration: original.duration,
    dismissDirection: original.dismissDirection,
  );
}

// Tone from the legacy backgroundColor convention (call sites signal errors
// with Colors.red etc.). Heuristic on channels so every shade maps sanely;
// null/neutral greys → no accent.
Color? _toneOf(Color? c) {
  if (c == null) return null;
  final r = c.red, g = c.green, b = c.blue;
  if (g > r && g > b && g > 120) return kMimiGood; // success
  if (r > 170 && g > 110 && b < 90) return kMimiHeadsUp; // warning
  if (r > 150 && r > g * 3 ~/ 2 && r > b * 3 ~/ 2) {
    return kMimiDanger; // danger
  }
  return null;
}

/// The cloud itself. In Mimi's voice: her star → two rising thought-dots →
/// the bubble, popping in as a staggered scale (the cloud visibly "comes
/// from" her). Otherwise the bubble alone. Pure presentation — no state is
/// synced anywhere.
class _MimiCloudSnack extends StatefulWidget {
  final Widget child;
  final Color? tone;
  final SnackBarAction? action;
  final MimiPose? mimi;

  const _MimiCloudSnack({required this.child, this.tone, this.action, this.mimi});

  @override
  State<_MimiCloudSnack> createState() => _MimiCloudSnackState();
}

class _MimiCloudSnackState extends State<_MimiCloudSnack>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  )..forward();

  @override
  void dispose() {
    _pop.dispose();
    super.dispose();
  }

  Animation<double> _stage(double begin, double end, [Curve curve = Curves.easeOutBack]) =>
      CurvedAnimation(parent: _pop, curve: Interval(begin, end, curve: curve));

  Widget _dot(double size) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: Colors.white,
          shape: BoxShape.circle,
          border: Border.all(color: MimiPanelTheme.border),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final borderColor =
        widget.tone?.withOpacity(0.55) ?? MimiPanelTheme.border;
    final mimi = widget.mimi;

    return Align(
      alignment: Alignment.bottomLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            // Mimi, when the words are hers: her star, then the thought dots.
            if (mimi != null) ...[
              ScaleTransition(
                scale: _stage(0.0, 0.45),
                child: MimiStar(pose: mimi, size: 30),
              ),
              // Thought dots, rising toward the cloud.
              SizedBox(
                width: 18,
                height: 34,
                child: Stack(
                  children: [
                    Positioned(
                      left: 3,
                      bottom: 2,
                      child: ScaleTransition(
                        scale: _stage(0.15, 0.55),
                        child: _dot(5),
                      ),
                    ),
                    Positioned(
                      right: 1,
                      bottom: 14,
                      child: ScaleTransition(
                        scale: _stage(0.25, 0.65),
                        child: _dot(7.5),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            // The cloud.
            Flexible(
              child: ScaleTransition(
                scale: mimi == null ? _stage(0.0, 1.0) : _stage(0.3, 1.0),
                alignment: Alignment.bottomLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    // The tail corner points at whoever speaks; with no one
                    // behind the words, all four corners are round.
                    borderRadius: BorderRadius.only(
                      topLeft: const Radius.circular(16),
                      topRight: const Radius.circular(16),
                      bottomRight: const Radius.circular(16),
                      bottomLeft: Radius.circular(mimi == null ? 16 : 5),
                    ),
                    border: Border.all(color: borderColor, width: 1.2),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.10),
                        blurRadius: 16,
                        offset: const Offset(0, 5),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: DefaultTextStyle.merge(
                          style: const TextStyle(
                            color: kMimiText,
                            fontSize: MimiType.body,
                            height: 1.35,
                            fontWeight: FontWeight.w500,
                          ),
                          child: IconTheme.merge(
                            data: const IconThemeData(
                              color: kMimiMuted,
                            ),
                            child: widget.child,
                          ),
                        ),
                      ),
                      // Absorbed SnackBarAction: rendered inside the cloud
                      // (Mimi offering the follow-up), dismissing on tap like
                      // the Material one did.
                      if (widget.action != null) ...[
                        const SizedBox(width: 6),
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                            ),
                            // skyBlue is too light on the white cloud — use
                            // the Mimi secondary (readable) unless a tone
                            // accent overrides.
                            foregroundColor:
                                widget.tone ?? kMimiInk,
                          ),
                          onPressed: () {
                            widget.action!.onPressed();
                            ScaffoldMessenger.maybeOf(context)
                                ?.hideCurrentSnackBar();
                          },
                          child: Text(
                            widget.action!.label,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: MimiType.body,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
