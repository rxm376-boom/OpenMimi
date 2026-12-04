import 'package:flutter/material.dart';

import 'centered_content.dart';

// ══ THE GUEST'S COLUMN, PUT AWAY (owner, Sep 25 2026) ═══════════════════════
//
// For a guest the event is the reason they are here; the chat and their alerts
// are a side thing, and on many events there is nothing in them. So beside a
// wide event the column opens by itself only when there is something: messages
// in the chat, or alerts from this event. Otherwise the event stands alone – at
// the SAME width, in the middle – and the column is a tap away. Opening it
// slides the event left and the column in beside it: the split every desktop
// surface draws (`FrameSplit`), arrived at rather than jumped to.
//
// A HOST'S COLUMN FOLDS THE SAME WAY (owner, Sep 27 2026) – the desk, or Make
// it yours while it is up – but starts open: the desk is what a host opens the
// event to act on. Put away, the star in the toolbar brings the desk back and
// Make it yours' bar brings the panel back (miniapp_screen `_setHostColumn`).

/// Does the guest's column start open? The guest's own choice on this device
/// (`'open'` / `'folded'`) beats the default, which is: open when there is
/// something in it.
bool guestColumnStartsOpen({
  String? saved,
  required bool hasAlerts,
  required bool hasMessages,
}) {
  if (saved == 'open') return true;
  if (saved == 'folded') return false;
  return hasAlerts || hasMessages;
}

/// How long the event and the column take to slide.
const Duration kGuestColumnSlide = Duration(milliseconds: 260);

/// The framed event and the guest's column beside it – or the event alone in
/// the middle, at the same width.
///
/// [animate] is false for the first decision of a visit, so an event whose
/// column starts open is simply drawn open. [leaving] keeps the column in the
/// tree while it slides out; folded and still, it is not built at all, so
/// nothing in it (the alerts list marks itself read) runs unseen.
class GuestColumnFrame extends StatelessWidget {
  const GuestColumnFrame({
    super.key,
    required this.open,
    required this.main,
    required this.side,
    this.animate = true,
    this.leaving = false,
  });

  final bool open;
  final bool animate;
  final bool leaving;
  final Widget main;
  final Widget side;

  @override
  Widget build(BuildContext context) {
    final d = animate ? kGuestColumnSlide : Duration.zero;
    const curve = Curves.easeOutCubic;
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        // The primary column FrameSplit would give it, open or not.
        final mainW = (w - kFrameGap - kFrameSideWidth).clamp(0.0, w);
        return Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            AnimatedPositioned(
              key: const ValueKey('guest-frame-main'),
              duration: d,
              curve: curve,
              top: 0,
              bottom: 0,
              width: mainW,
              left: open ? 0 : (w - mainW) / 2,
              child: main,
            ),
            if (open || leaving)
              Positioned(
                key: const ValueKey('guest-frame-side'),
                top: 0,
                bottom: 0,
                width: kFrameSideWidth,
                left: mainW + kFrameGap,
                child: TweenAnimationBuilder<double>(
                  // Enters from the frame's right edge and leaves the same way.
                  tween: Tween(begin: animate ? 1 : 0, end: open ? 0 : 1),
                  duration: d,
                  curve: curve,
                  builder: (context, v, child) => Transform.translate(
                    offset: Offset(v * (kFrameSideWidth + kFrameGap), 0),
                    child: Opacity(opacity: (1 - v).clamp(0.0, 1.0), child: child),
                  ),
                  child: IgnorePointer(ignoring: !open, child: side),
                ),
              ),
          ],
        );
      },
    );
  }
}
