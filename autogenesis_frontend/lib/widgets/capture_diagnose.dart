import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import 'mimi_ui.dart';

/// CAPTURE DIAGNOSIS (Edit Mode) — the "point at a problem" tool.
///
/// [CaptureSelectionOverlay] is a full-area rubber-band selector the host
/// mounts OVER the rendered app (and outside its RepaintBoundary, so the
/// overlay itself is never captured). The owner drags a rectangle around the
/// part that looks wrong, optionally types a note, and confirms; the host
/// then snapshots the boundary, crops to the selection, and sends it for a
/// vision diagnosis. Everything here is renderer-ephemeral interaction state
/// — nothing is synced and nothing touches the AST.
class CaptureSelectionOverlay extends StatefulWidget {
  final DesignTokens tokens;

  /// Called with the selection in GLOBAL coordinates (the host converts to
  /// its RepaintBoundary's local space) plus the owner's optional note.
  final void Function(Rect globalRect, String? note) onConfirm;
  final VoidCallback onCancel;

  const CaptureSelectionOverlay({
    super.key,
    required this.tokens,
    required this.onConfirm,
    required this.onCancel,
  });

  @override
  State<CaptureSelectionOverlay> createState() =>
      _CaptureSelectionOverlayState();
}

class _CaptureSelectionOverlayState extends State<CaptureSelectionOverlay> {
  Offset? _dragStart;
  Rect? _rect; // local (overlay) coordinates
  bool _dragging = false;
  final TextEditingController _note = TextEditingController();

  // Selections smaller than this are treated as a stray tap, not a region.
  static const double _minSide = 24;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _onPanStart(DragStartDetails d) {
    setState(() {
      _dragStart = d.localPosition;
      _rect = Rect.fromPoints(d.localPosition, d.localPosition);
      _dragging = true;
    });
  }

  void _onPanUpdate(DragUpdateDetails d) {
    final start = _dragStart;
    if (start == null) return;
    setState(() => _rect = Rect.fromPoints(start, d.localPosition));
  }

  void _onPanEnd(DragEndDetails d) {
    setState(() {
      _dragging = false;
      final r = _rect;
      if (r == null || r.width < _minSide || r.height < _minSide) {
        _rect = null; // too small to mean anything — let them try again
      }
    });
  }

  void _confirm() {
    final r = _rect;
    if (r == null) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    final global = Rect.fromPoints(
      box.localToGlobal(r.topLeft),
      box.localToGlobal(r.bottomRight),
    );
    final note = _note.text.trim();
    widget.onConfirm(global, note.isEmpty ? null : note);
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tokens;
    final hasSelection = _rect != null && !_dragging;
    return Stack(
      children: [
        // The drag surface + dimmed scrim with a clear hole over the selection.
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: _onPanStart,
            onPanUpdate: _onPanUpdate,
            onPanEnd: _onPanEnd,
            child: CustomPaint(
              painter: _SelectionScrimPainter(
                rect: _rect,
                accent: tok.accent,
              ),
            ),
          ),
        ),
        // Instruction chip + cancel, pinned to the top.
        Positioned(
          top: 12,
          left: 12,
          right: 12,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Material(
                  color: tok.surface,
                  elevation: 4,
                  borderRadius: BorderRadius.circular(999),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.center_focus_strong,
                          size: 16,
                          color: tok.accent,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            _rect == null
                                ? 'Drag a box around the problem'
                                : 'Adjust, or drag again to redo',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: MimiType.body, color: tok.text),
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: widget.onCancel,
                          borderRadius: BorderRadius.circular(999),
                          child: Padding(
                            padding: const EdgeInsets.all(2),
                            child: Icon(
                              Icons.close_rounded,
                              size: 16,
                              color: tok.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        // Confirm bar: appears once a real selection exists.
        if (hasSelection)
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: Material(
              color: tok.surface,
              elevation: 6,
              borderRadius: BorderRadius.circular(14),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _note,
                        maxLines: 1,
                        maxLength: 300,
                        style: TextStyle(fontSize: MimiType.body, color: tok.text),
                        decoration: InputDecoration(
                          isDense: true,
                          counterText: '',
                          hintText: "What's wrong here? (optional)",
                          hintStyle: TextStyle(
                            fontSize: MimiType.rowLine,
                            color: tok.textFaint,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: tok.border),
                          ),
                        ),
                        onSubmitted: (_) => _confirm(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: _confirm,
                      style: FilledButton.styleFrom(
                        backgroundColor: tok.accent,
                        foregroundColor: tok.onAccent,
                      ),
                      icon: const Icon(Icons.troubleshoot, size: 18),
                      label: const Text('Diagnose'),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Dim everything outside the selection; accent-outline the selection itself.
class _SelectionScrimPainter extends CustomPainter {
  final Rect? rect;
  final Color accent;

  _SelectionScrimPainter({required this.rect, required this.accent});

  @override
  void paint(Canvas canvas, Size size) {
    final full = Offset.zero & size;
    final scrim = Paint()..color = Colors.black.withOpacity(0.45);
    final r = rect;
    if (r == null) {
      canvas.drawRect(full, scrim);
      return;
    }
    final sel = r.intersect(full);
    final hole = Path.combine(
      PathOperation.difference,
      Path()..addRect(full),
      Path()..addRRect(RRect.fromRectAndRadius(sel, const Radius.circular(6))),
    );
    canvas.drawPath(hole, scrim);
    canvas.drawRRect(
      RRect.fromRectAndRadius(sel, const Radius.circular(6)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = accent,
    );
  }

  @override
  bool shouldRepaint(_SelectionScrimPainter old) =>
      old.rect != rect || old.accent != accent;
}

/// The diagnosis result (or its progress), floated above the edit bar.
/// "Fix it" hands the suggested instruction — plus the capture itself — to
/// the edit bar; the actual change still rides the normal evolve → draft →
/// publish path, so this card is strictly read-only.
class DiagnosisResultCard extends StatelessWidget {
  final DesignTokens tokens;
  final bool loading;
  final String? error;
  final String? severity; // low | medium | high
  final String? diagnosis;
  final String? fixPrompt;
  final VoidCallback? onFix;
  final VoidCallback onDismiss;

  const DiagnosisResultCard({
    super.key,
    required this.tokens,
    required this.loading,
    this.error,
    this.severity,
    this.diagnosis,
    this.fixPrompt,
    this.onFix,
    required this.onDismiss,
  });

  Color _severityColor(DesignTokens tok) {
    switch (severity) {
      case 'high':
        return tok.toneColor('danger');
      case 'low':
        return tok.toneColor('info');
      default:
        return tok.toneColor('warning');
    }
  }

  @override
  Widget build(BuildContext context) {
    final tok = tokens;
    return Material(
      color: tok.surface,
      elevation: 8,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: loading
            ? Row(
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: tok.accent,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Looking at that area…',
                      style: TextStyle(fontSize: MimiType.body, color: tok.text),
                    ),
                  ),
                  InkWell(
                    onTap: onDismiss,
                    borderRadius: BorderRadius.circular(999),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.close_rounded,
                        size: 16,
                        color: tok.textMuted,
                      ),
                    ),
                  ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (error == null) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: _severityColor(tok).withOpacity(0.12),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            (severity ?? 'medium').toUpperCase(),
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.6,
                              color: _severityColor(tok),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text(
                          error == null ? 'Diagnosis' : "Couldn't diagnose",
                          style: TextStyle(
                            fontSize: MimiType.body,
                            fontWeight: FontWeight.w700,
                            color: tok.textStrong,
                          ),
                        ),
                      ),
                      InkWell(
                        onTap: onDismiss,
                        borderRadius: BorderRadius.circular(999),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: tok.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    error ?? diagnosis ?? '',
                    style: TextStyle(
                      fontSize: MimiType.body,
                      height: 1.35,
                      color: tok.text,
                    ),
                  ),
                  if (error == null &&
                      fixPrompt != null &&
                      fixPrompt!.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.icon(
                        onPressed: onFix,
                        style: FilledButton.styleFrom(
                          backgroundColor: tok.accent,
                          foregroundColor: tok.onAccent,
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(Icons.auto_fix_high, size: 16),
                        label: const Text('Fix it'),
                      ),
                    ),
                  ],
                ],
              ),
      ),
    );
  }
}
