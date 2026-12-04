// lib/adaptive_modal.dart
//
// One place to present a transient "sheet" so it feels native on BOTH phones
// and desktop/tablet. On a narrow surface it's a Material bottom sheet; at/above
// [kAdaptiveSheetBreakpoint] it's a centered, width-constrained dialog. A
// full-width bottom sheet pinned to the bottom of a wide desktop window reads as
// broken — this keeps every transient surface honest across devices.
//
// Deliberately dependency-free (only flutter/material) so both the app shell
// (lib/ui/*) and the mini-app renderer (lib/renderer/*) can share it without any
// coupling between those layers.
//
// The `builder`'s content should size ITSELF (SingleChildScrollView, a
// mainAxisSize.min Column, a shrink-wrapped ListView, or its own ConstrainedBox +
// Flexible) — exactly what a good bottom-sheet body already does — so the same
// widget drops into the dialog unchanged and scrolls when it's tall.

import 'package:flutter/material.dart';

/// Width at/above which a sheet is shown in its wide form (dialog or side panel)
/// instead of a bottom sheet. Mirrors the renderer's wide breakpoint so shell and
/// mini-app surfaces flip at the same point.
const double kAdaptiveSheetBreakpoint = 760;

/// How a sheet presents on a WIDE surface.
/// - [dialog]: a centered, width-constrained card (the default — pickers, menus,
///   short panels).
/// - [sidePanel]: a full-height panel that slides in from the right (for a
///   larger, screen-like surface — a manager or an embedded screen).
enum AdaptiveWideMode { dialog, sidePanel }

/// Present [builder] adaptively: a bottom sheet on a narrow surface, and on a
/// wide one either a centered dialog or a right-side slide-in panel (per
/// [wideMode]). One entry point for every transient surface across phone,
/// tablet, and desktop. Returns whatever the content pops with, like the
/// underlying `showModalBottomSheet`/`showDialog`/`showGeneralDialog`.
///
/// The [builder] should return just the BODY; per-mode chrome (a dialog frame, a
/// side-panel close button + full height, a sheet drag handle) is added here. For
/// a screen-like body that needs a bounded height inside the bottom sheet, pass
/// [sheetHeightFactor] (e.g. 0.92) — the side-panel/dialog paths bound height on
/// their own.
Future<T?> showAdaptiveSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  double breakpoint = kAdaptiveSheetBreakpoint,
  double maxWidth = 480,
  double maxHeight = 620,
  double? sheetHeightFactor,
  AdaptiveWideMode wideMode = AdaptiveWideMode.dialog,
  double sidePanelWidth = 460,
  bool isScrollControlled = true,
  bool showDragHandle = false,
  ShapeBorder? sheetShape,
  bool barrierDismissible = true,
  String barrierLabel = 'Panel',
  Duration transitionDuration = const Duration(milliseconds: 240),
  // A hoisted Modal (renderer/_ModalOverlay) hosts its content in a NESTED
  // Navigator so routes opened from inside it paint above the modal card. Any
  // caller inside a modal must pass `false` here, or the wide branches below
  // (showGeneralDialog / showDialog, both root-by-default) escape to the root
  // Navigator and render BEHIND the modal — while the narrow branch
  // (showModalBottomSheet, nested-by-default) works. That split is why this
  // parameter exists: without it the same call is correct on a phone and
  // broken on a desktop.
  bool useRootNavigator = true,
}) {
  final wide = MediaQuery.of(context).size.width >= breakpoint;

  if (wide && wideMode == AdaptiveWideMode.sidePanel) {
    // showDialog and showModalBottomSheet carry the opener's themes onto
    // the new route; showGeneralDialog does not, so carry them here – a side
    // panel opened from a house screen keeps its look (dark mode included,
    // HOUSE-PALETTE-PLAN), and one opened inside an event stays in it.
    final themes = InheritedTheme.capture(
      from: context,
      to: Navigator.of(context, rootNavigator: useRootNavigator).context,
    );
    return showGeneralDialog<T>(
      context: context,
      useRootNavigator: useRootNavigator,
      barrierDismissible: barrierDismissible,
      barrierLabel: barrierLabel,
      barrierColor: Colors.black.withValues(alpha: 0.4),
      transitionDuration: transitionDuration,
      pageBuilder: (ctx, _, __) => themes.wrap(Builder(
        builder: (ctx) => Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: backgroundColor ?? Theme.of(ctx).colorScheme.surface,
          elevation: 8,
          child: SizedBox(
            width: sidePanelWidth,
            height: double.infinity,
            child: SafeArea(
              child: Column(
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ),
                  // A full-height panel gives the body bounded height, so a
                  // screen-like child (its own Expanded/list) lays out cleanly.
                  Expanded(child: builder(ctx)),
                ],
              ),
            ),
          ),
        ),
      ),
      )),
      transitionBuilder: (ctx, anim, _, child) => SlideTransition(
        position: Tween(begin: const Offset(1, 0), end: Offset.zero)
            .animate(CurvedAnimation(parent: anim, curve: Curves.easeOut)),
        child: child,
      ),
    );
  }

  if (wide) {
    return showDialog<T>(
      context: context,
      useRootNavigator: useRootNavigator,
      barrierDismissible: barrierDismissible,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        backgroundColor: backgroundColor,
        insetPadding: const EdgeInsets.all(24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
          // The content owns its own height (min/scroll), so the dialog sizes to
          // it up to maxHeight, then the content scrolls.
          child: builder(ctx),
        ),
      ),
    );
  }

  return showModalBottomSheet<T>(
    context: context,
    useRootNavigator: useRootNavigator,
    isScrollControlled: isScrollControlled,
    showDragHandle: showDragHandle,
    backgroundColor: backgroundColor,
    shape: sheetShape,
    builder: sheetHeightFactor == null
        ? builder
        : (ctx) => FractionallySizedBox(
              heightFactor: sheetHeightFactor,
              child: builder(ctx),
            ),
  );
}
