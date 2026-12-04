import 'dart:math' as math;

import 'package:flutter/material.dart';

/// A hue/saturation WHEEL plus a brightness slider — the visual "pick any
/// color" control. Angle around the wheel = hue, distance from the center =
/// saturation. A hex field under it takes a colour by its code: a host
/// matching a restaurant's or a family's colour had no way to type it
/// (WALK-LOG Journey 37, Part 1 #7).
class WheelColorPicker extends StatefulWidget {
  final Color initial;
  final ValueChanged<Color> onChanged;
  final double size;

  const WheelColorPicker({
    super.key,
    required this.initial,
    required this.onChanged,
    this.size = 220,
  });

  @override
  State<WheelColorPicker> createState() => _WheelColorPickerState();
}

class _WheelColorPickerState extends State<WheelColorPicker> {
  late HSVColor _hsv = HSVColor.fromColor(widget.initial);
  late final TextEditingController _hex = TextEditingController(text: _hexOf(widget.initial));

  static String _hexOf(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _emit() {
    final c = _hsv.toColor();
    final h = _hexOf(c);
    if (_hex.text.toUpperCase() != h) _hex.text = h;
    widget.onChanged(c);
  }

  void _typed(String v) {
    final m = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(v.trim());
    if (m == null) return;
    final c = Color(0xFF000000 | int.parse(m.group(1)!, radix: 16));
    setState(() => _hsv = HSVColor.fromColor(c));
    widget.onChanged(c);
  }

  void _handle(Offset local) {
    final r = widget.size / 2;
    final dx = local.dx - r;
    final dy = local.dy - r;
    final hue = (math.atan2(dy, dx) * 180 / math.pi + 360) % 360;
    final sat = (math.sqrt(dx * dx + dy * dy) / r).clamp(0.0, 1.0);
    setState(() => _hsv = _hsv.withHue(hue).withSaturation(sat));
    _emit();
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.size / 2;
    final angle = _hsv.hue * math.pi / 180;
    final thumb = Offset(
      r + math.cos(angle) * _hsv.saturation * r,
      r + math.sin(angle) * _hsv.saturation * r,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onPanDown: (d) => _handle(d.localPosition),
          onPanUpdate: (d) => _handle(d.localPosition),
          child: SizedBox(
            width: widget.size,
            height: widget.size,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                CustomPaint(
                  size: Size.square(widget.size),
                  painter: _WheelPainter(value: _hsv.value),
                ),
                Positioned(
                  left: thumb.dx - 11,
                  top: thumb.dy - 11,
                  child: IgnorePointer(
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _hsv.toColor(),
                        border: Border.all(color: Colors.white, width: 2.5),
                        boxShadow: const [
                          BoxShadow(color: Colors.black38, blurRadius: 4),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        // Brightness: dark → the fully-bright hue.
        Row(
          children: [
            Icon(Icons.brightness_low,
                size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
            Expanded(
              child: Slider(
                value: _hsv.value,
                activeColor:
                    _hsv.withValue(math.max(_hsv.value, 0.25)).toColor(),
                onChanged: (v) {
                  setState(() => _hsv = _hsv.withValue(v));
                  _emit();
                },
              ),
            ),
            Icon(Icons.brightness_high,
                size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
          ],
        ),
        SizedBox(
          width: widget.size,
          child: TextField(
            key: const ValueKey('wheel-hex'),
            controller: _hex,
            onChanged: _typed,
            maxLength: 7,
            decoration: const InputDecoration(
              labelText: 'Or type its code',
              hintText: '#B8860B',
              counterText: '',
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
        ),
      ],
    );
  }
}

class _WheelPainter extends CustomPainter {
  final double value;
  _WheelPainter({required this.value});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    // Hue around the rim…
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = SweepGradient(
          colors: [
            for (var h = 0; h <= 360; h += 30)
              HSVColor.fromAHSV(1, (h % 360).toDouble(), 1, value).toColor(),
          ],
        ).createShader(rect),
    );
    // …desaturating toward the center.
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          colors: [
            HSVColor.fromAHSV(1, 0, 0, value).toColor(),
            HSVColor.fromAHSV(0, 0, 0, value).toColor(),
          ],
        ).createShader(rect),
    );
    canvas.drawCircle(
      center,
      radius - 0.5,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = Colors.black12,
    );
  }

  @override
  bool shouldRepaint(_WheelPainter old) => old.value != value;
}

/// Wheel picker in a dialog. Resolves to the chosen color, or null on cancel.
Future<Color?> showWheelColorPicker(
  BuildContext context, {
  required Color initial,
}) {
  var current = initial;
  return showDialog<Color>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Pick a color'),
      content: WheelColorPicker(
        initial: initial,
        onChanged: (c) => current = c,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, current),
          child: const Text('Use color'),
        ),
      ],
    ),
  );
}
