// UNDER A MOUSE, A PHOTO ANSWERS (owner, Sep 29 2026) – one hover for every
// contact sheet of photos and files: an event's Photos section and Photos &
// files. The picture eases in inside its frame and the frame takes an
// outline, so a sheet of pictures reads as things to open. A touch screen
// never hovers.

import 'package:flutter/material.dart';

/// Builds its child knowing whether a mouse is over it, with the click
/// cursor.
class HoverBuilder extends StatefulWidget {
  const HoverBuilder({super.key, required this.builder});

  final Widget Function(bool hover) builder;

  @override
  State<HoverBuilder> createState() => _HoverBuilderState();
}

class _HoverBuilderState extends State<HoverBuilder> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: widget.builder(_hover),
      );
}

/// A contact-sheet tile's face under a mouse: [child] eases in inside the
/// rounded frame, and the frame takes [outline].
class HoverTileFace extends StatelessWidget {
  const HoverTileFace({
    super.key,
    required this.hover,
    required this.outline,
    required this.radius,
    required this.child,
  });

  final bool hover;
  final Color outline;
  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: outline.withValues(alpha: hover ? 1 : 0), width: 2),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: AnimatedScale(
            scale: hover ? 1.06 : 1,
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            child: child,
          ),
        ),
      );
}
