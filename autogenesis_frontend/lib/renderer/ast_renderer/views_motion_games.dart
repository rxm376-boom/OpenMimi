part of '../ast_renderer.dart';

// Private widgets behind motion, local time, pay link, games, voice and audio.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

// ============================================================================
// ENTRANCE FADE — once-only fade + slide-up when a node first mounts.
// ============================================================================
//
// Used to bring Bands in on first render. Because this is a StatefulWidget at a
// stable position in the tree, its State survives parent rebuilds, so the
// animation runs ONCE on mount — not on every state sync. That's the principle
// in practice: entrance is pure ephemeral polish the renderer owns, never synced.
class _EntranceFade extends StatefulWidget {
  final Widget child;
  const _EntranceFade({super.key, required this.child});

  @override
  State<_EntranceFade> createState() => _EntranceFadeState();
}

class _EntranceFadeState extends State<_EntranceFade>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  bool _started = false;

  // REDUCE MOTION, and the thumbnails (walk, Sep 22 2026). Started here rather
  // than in the controller's initializer because only here can it read the
  // MediaQuery: with animations off – the device's reduce-motion setting, or a
  // VibeTile, which turns them off for its thumbnail – the band is simply
  // there. In the "Make it yours" strip the fade stuck at nothing and every
  // look tile drew a blank band until something redrew it.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _c.value = 1;
    } else {
      _c.forward();
    }
  }

  late final Animation<double> _fade = CurvedAnimation(
    parent: _c,
    curve: Curves.easeOut,
  );
  late final Animation<Offset> _slide = Tween<Offset>(
    begin: const Offset(0, 0.035),
    end: Offset.zero,
  ).animate(CurvedAnimation(parent: _c, curve: Curves.easeOutCubic));

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _fade,
      child: SlideTransition(position: _slide, child: widget.child),
    );
  }
}

// ============================================================================
// SHIMMER — animated loading sweep over Skeleton placeholders.
// ============================================================================
class _Shimmer extends StatefulWidget {
  final Widget child;
  final Color base;
  final Color highlight;
  const _Shimmer({
    required this.child,
    required this.base,
    required this.highlight,
  });

  @override
  State<_Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<_Shimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) {
        return ShaderMask(
          blendMode: BlendMode.srcATop,
          shaderCallback: (rect) {
            return LinearGradient(
              colors: [widget.base, widget.highlight, widget.base],
              stops: const [0.1, 0.3, 0.4],
              begin: const Alignment(-1.0, -0.3),
              end: const Alignment(1.0, 0.3),
              transform: _SlideGradient(_c.value),
            ).createShader(rect);
          },
          child: child,
        );
      },
    );
  }
}

class _SlideGradient extends GradientTransform {
  final double t; // 0..1
  const _SlideGradient(this.t);
  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) {
    return Matrix4.translationValues(bounds.width * (t * 2 - 1) * 1.5, 0, 0);
  }
}

// ============================================================================
// BOUND TEXT FIELD — fixed clear semantics
// ============================================================================
//
// THE FIX: the controller reconciles against [syncedValue] on every rebuild.
// When an action clears the bound key (publish → ""), syncedValue becomes ""
// and the field clears — deterministically — UNLESS the user is mid-edit with
// unsynced local keystrokes. We treat syncedValue as authoritative whenever it
// differs from the controller's text AND the field is not focused, which covers
// programmatic clears/sets while never yanking text out from under a typist.

class _LocalTimeCard extends StatefulWidget {
  final DesignTokens tok;
  final Map<String, dynamic> data;
  final String label;
  final String format;
  final bool showDate;
  final String tone;

  const _LocalTimeCard({
    required this.tok,
    required this.data,
    required this.label,
    required this.format,
    required this.showDate,
    required this.tone,
  });

  @override
  State<_LocalTimeCard> createState() => _LocalTimeCardState();
}

class _LocalTimeCardState extends State<_LocalTimeCard> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    // Current time is ephemeral UI state. Refresh locally; never synchronize it.
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  int? get _offsetSeconds {
    final raw = widget.data['utc_offset_seconds'];
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '');
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    final offset = _offsetSeconds;
    final zone = widget.data['timezone']?.toString() ?? '';
    final abbreviation = widget.data['timezone_abbreviation']?.toString() ?? '';
    final city = widget.data['city']?.toString() ?? '';
    final label = widget.label.isNotEmpty
        ? widget.label
        : (city.isNotEmpty ? city : zone);
    final color = tok.toneColor(widget.tone);

    if (offset == null) {
      return Container(
        width: double.infinity,
        padding: tok.pad('normal'),
        decoration: BoxDecoration(
          color: tok.toneSoft(widget.tone),
          borderRadius: tok.brFor('card'),
        ),
        child: Row(
          children: [
            Icon(Icons.schedule, color: tok.inkOrText(color)),
            SizedBox(width: tok.space('snug')),
            Expanded(
              child: Text(
                // An explicit label already names the thing ("Your local time")
                // — appending "time" would double it. Only the city/zone
                // fallback needs the word added ("Tokyo time unavailable").
                widget.label.isNotEmpty
                    ? '$label unavailable'
                    : label.isEmpty
                    ? 'Local time unavailable'
                    : '$label time unavailable',
                style: tok.bodyStyle('sm', color: tok.textMuted),
              ),
            ),
          ],
        ),
      );
    }

    // Open-Meteo supplies the current offset for the resolved IANA zone.
    // Refreshes therefore pick up daylight-saving transitions without AST math.
    final wallTime = DateTime.now().toUtc().add(Duration(seconds: offset));
    final time = DateFormat(
      widget.format == '24h' ? 'HH:mm' : 'h:mm a',
    ).format(wallTime);
    final date = DateFormat('EEE, MMM d').format(wallTime);
    final zoneLabel = abbreviation.isNotEmpty ? abbreviation : zone;

    return Container(
      width: double.infinity,
      padding: tok.pad('relaxed'),
      decoration: BoxDecoration(
        color: tok.toneSoft(widget.tone),
        borderRadius: tok.brFor('card'),
        border: Border.all(color: color.withOpacity(0.20)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: color.withOpacity(0.14),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.schedule_rounded, color: color),
          ),
          SizedBox(width: tok.space('normal')),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (label.isNotEmpty)
                  Text(label, style: tok.bodyStyle('sm', color: tok.textMuted)),
                Text(time, style: tok.headingStyle('h2')),
                if (widget.showDate || zoneLabel.isNotEmpty)
                  Text(
                    [
                      if (widget.showDate) date,
                      if (zoneLabel.isNotEmpty) zoneLabel,
                    ].join(' · '),
                    style: tok.bodyStyle('xs', color: tok.textFaint),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BoundTextField extends StatefulWidget {
  final String syncedValue;
  final InputDecoration decoration;
  final TextInputType keyboardType;
  final int minLines;
  final int maxLines;
  final TextStyle style;
  final void Function(String) onChanged;

  const _BoundTextField({
    required this.syncedValue,
    required this.decoration,
    required this.keyboardType,
    required this.minLines,
    required this.maxLines,
    required this.style,
    required this.onChanged,
  });

  @override
  State<_BoundTextField> createState() => _BoundTextFieldState();
}

class _BoundTextFieldState extends State<_BoundTextField> {
  late final TextEditingController _ctrl;
  late final FocusNode _focus;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.syncedValue);
    _focus = FocusNode();
  }

  @override
  void didUpdateWidget(_BoundTextField old) {
    super.didUpdateWidget(old);
    // Reconcile only when the authoritative value diverges from what's shown,
    // and the user isn't actively typing into this field. This makes
    // programmatic clears (publish/reset) and sets land reliably, while never
    // interrupting an in-progress edit.
    if (widget.syncedValue != _ctrl.text && !_focus.hasFocus) {
      _ctrl.text = widget.syncedValue;
      _ctrl.selection = TextSelection.collapsed(offset: _ctrl.text.length);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _ctrl,
      focusNode: _focus,
      decoration: widget.decoration,
      keyboardType: widget.keyboardType,
      minLines: widget.minLines,
      maxLines: widget.maxLines,
      style: widget.style,
      onChanged: widget.onChanged,
    );
  }
}

// ============================================================================
// PAY LINK SETUP DIALOG — owner pastes their payment link once (PayButton's
// unconfigured state). Light validation only: it must parse as an http(s) URL;
// provider recognition happens at pay time, not here.
// ============================================================================
class _PayLinkSetupDialog extends StatefulWidget {
  final DesignTokens tok;
  final void Function(String url) onSave;

  const _PayLinkSetupDialog({required this.tok, required this.onSave});

  @override
  State<_PayLinkSetupDialog> createState() => _PayLinkSetupDialogState();
}

class _PayLinkSetupDialogState extends State<_PayLinkSetupDialog> {
  final _ctrl = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _save() {
    var raw = _ctrl.text.trim();
    if (raw.isEmpty) {
      setState(() => _error = 'Paste a link first.');
      return;
    }
    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      raw = 'https://$raw';
    }
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host.isEmpty || !uri.host.contains('.')) {
      setState(() => _error = "That doesn't look like a link.");
      return;
    }
    widget.onSave(raw);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: widget.tok.surface,
      surfaceTintColor: Colors.transparent,
      title: const Text('Your payment link'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _ctrl,
              autofocus: true,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                hintText: 'venmo.com/u/yourname',
                errorText: _error,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => _save(),
            ),
            const SizedBox(height: 8),
            Text(
              'Works with Venmo, PayPal.me, Cash App, Stripe payment links, '
              'or any page where people can pay you. Amounts are filled in '
              'automatically where the provider supports it.',
              style: TextStyle(fontSize: 12, color: widget.tok.textMuted),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          style: eventPanelLinkStyle(widget.tok),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(style: eventPanelPrimaryStyle(widget.tok), onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

// ============================================================================
// SPIN WHEEL VIEW — owns the spin animation (ephemeral by construction: it
// lives in this State object, unaddressable from the AST). Reports only the
// landed option index via onResult.
// ============================================================================
class _SpinWheelView extends StatefulWidget {
  final DesignTokens tok;
  final List<String> labels;
  final double size;
  final String buttonLabel;
  final void Function(int index) onResult;

  const _SpinWheelView({
    super.key,
    required this.tok,
    required this.labels,
    required this.size,
    required this.buttonLabel,
    required this.onResult,
  });

  @override
  State<_SpinWheelView> createState() => _SpinWheelViewState();
}

class _SpinWheelViewState extends State<_SpinWheelView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3600),
  );
  late final Animation<double> _anim = CurvedAnimation(
    parent: _ctrl,
    curve: Curves.easeOutCubic,
  );
  double _from = 0;
  double _to = 0;
  int? _landed;
  bool _spinning = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _spin() {
    if (_spinning) return;
    final n = widget.labels.length;
    final seg = 2 * math.pi / n;
    final winner = math.Random().nextInt(n);
    // The wheel is rotated by θ; slice i's center then sits at
    // (i + .5)·seg − π/2 + θ. The pointer is fixed at −π/2 (top), so landing
    // slice i under it needs θ ≡ −(i + .5)·seg (mod 2π). Add five full turns
    // for the show.
    final target = -(winner + 0.5) * seg;
    final current = _to % (2 * math.pi);
    setState(() {
      _from = _to;
      _to = _to - current + 5 * 2 * math.pi + target;
      _landed = null;
      _spinning = true;
    });
    _ctrl.forward(from: 0).whenComplete(() {
      if (!mounted) return;
      setState(() {
        _spinning = false;
        _landed = winner;
      });
      widget.onResult(winner);
    });
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: widget.size,
          height: widget.size,
          child: Stack(
            alignment: Alignment.center,
            children: [
              AnimatedBuilder(
                animation: _anim,
                builder: (context, child) => Transform.rotate(
                  angle: _from + (_to - _from) * _anim.value,
                  child: child,
                ),
                child: CustomPaint(
                  size: Size.square(widget.size),
                  painter: _WheelPainter(
                    labels: widget.labels,
                    colorAt: tok.chartColor,
                    rim: tok.border,
                  ),
                ),
              ),
              // Center hub.
              Container(
                width: widget.size * 0.14,
                height: widget.size * 0.14,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: tok.surface,
                  border: Border.all(color: tok.border, width: 2),
                ),
              ),
              // Fixed pointer at the top.
              Align(
                alignment: Alignment.topCenter,
                child: Icon(
                  Icons.arrow_drop_down,
                  size: 40,
                  color: tok.textStrong,
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: tok.space('snug')),
        if (_landed != null)
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('tight')),
            child: Text(
              widget.labels[_landed!],
              style: tok.headingStyle('h3', color: tok.accentStrong),
              textAlign: TextAlign.center,
            ),
          ),
        FilledButton(
          onPressed: _spinning ? null : _spin,
          style: FilledButton.styleFrom(backgroundColor: tok.accent),
          child: Text(
            _spinning ? '…' : widget.buttonLabel,
            style: tok.bodyStyle('md', weight: 'semibold', color: tok.onAccent),
          ),
        ),
      ],
    );
  }
}

class _WheelPainter extends CustomPainter {
  final List<String> labels;
  final Color Function(int) colorAt;
  final Color rim;

  _WheelPainter({
    required this.labels,
    required this.colorAt,
    required this.rim,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;
    final n = labels.length;
    final seg = 2 * math.pi / n;
    final rect = Rect.fromCircle(center: center, radius: radius);

    for (var i = 0; i < n; i++) {
      final start = i * seg - math.pi / 2;
      canvas.drawArc(rect, start, seg, true, Paint()..color = colorAt(i));
      canvas.drawArc(
        rect,
        start,
        seg,
        true,
        Paint()
          ..color = rim
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );

      // Label along the slice's mid-angle.
      final mid = start + seg / 2;
      var text = labels[i];
      if (text.length > 14) text = '${text.substring(0, 13)}…';
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: DesignTokens.inkOn(colorAt(i)),
            fontSize: (radius * 0.09).clamp(10.0, 15.0),
            fontWeight: FontWeight.w600,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: radius * 0.72);
      canvas.save();
      canvas.translate(
        center.dx + math.cos(mid) * radius * 0.6,
        center.dy + math.sin(mid) * radius * 0.6,
      );
      var rot = mid;
      // Keep text upright-ish: flip labels on the left half.
      if (mid > math.pi / 2 && mid < 3 * math.pi / 2) rot += math.pi;
      canvas.rotate(rot);
      tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
      canvas.restore();
    }

    // Outer rim.
    canvas.drawCircle(
      center,
      radius - 0.5,
      Paint()
        ..color = rim
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_WheelPainter old) =>
      old.labels != labels || old.colorAt != colorAt;
}

// ============================================================================
// SPIN BOTTLE VIEW — SpinWheel's variant:"bottle". Identical contract to the
// wheel (labels in, landed index out); different theatre: name chips sit in a
// ring, a painted bottle rotates in the middle and lands with its NECK pointed
// at the chosen chip, which lights up. The bottle itself is tappable (that's
// how people expect to spin a bottle) in addition to the button.
//
// Rotation math: chip i sits at angle i·seg − π/2 (i=0 at the top). At
// rotation 0 the bottle's neck points UP (−π/2), so pointing at chip i needs
// θ ≡ i·seg (mod 2π). Five full turns are added for the show, matching the
// wheel's choreography.
// ============================================================================
class _SpinBottleView extends StatefulWidget {
  final DesignTokens tok;
  final List<String> labels;
  final double size;
  final String buttonLabel;
  final void Function(int index) onResult;

  const _SpinBottleView({
    super.key,
    required this.tok,
    required this.labels,
    required this.size,
    required this.buttonLabel,
    required this.onResult,
  });

  @override
  State<_SpinBottleView> createState() => _SpinBottleViewState();
}

class _SpinBottleViewState extends State<_SpinBottleView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3600),
  );
  late final Animation<double> _anim = CurvedAnimation(
    parent: _ctrl,
    curve: Curves.easeOutCubic,
  );
  double _from = 0;
  double _to = 0;
  int? _landed;
  bool _spinning = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _spin() {
    if (_spinning) return;
    final n = widget.labels.length;
    final seg = 2 * math.pi / n;
    final winner = math.Random().nextInt(n);
    final target = winner * seg;
    final current = _to % (2 * math.pi);
    setState(() {
      _from = _to;
      _to = _to - current + 5 * 2 * math.pi + target;
      _landed = null;
      _spinning = true;
    });
    _ctrl.forward(from: 0).whenComplete(() {
      if (!mounted) return;
      setState(() {
        _spinning = false;
        _landed = winner;
      });
      widget.onResult(winner);
    });
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    final n = widget.labels.length;
    final seg = 2 * math.pi / n;
    final half = widget.size / 2;
    // Chips ring just inside the box; the bottle fills the middle.
    final chipRadius = half * 0.82;
    final bottleLength = half * 1.05;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: widget.size,
          height: widget.size,
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Subtle ring so the empty middle reads as a play surface.
              Container(
                width: chipRadius * 2,
                height: chipRadius * 2,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: tok.hairline, width: 1.5),
                ),
              ),
              // The bottle. Tapping it spins — that's the gesture everyone
              // tries first on a spin-the-bottle screen.
              GestureDetector(
                onTap: _spinning ? null : _spin,
                child: AnimatedBuilder(
                  animation: _anim,
                  builder: (context, child) => Transform.rotate(
                    angle: _from + (_to - _from) * _anim.value,
                    child: child,
                  ),
                  child: CustomPaint(
                    size: Size(bottleLength * 0.4, bottleLength),
                    painter: _BottlePainter(
                      body: tok.accentStrong,
                      shine: tok.onAccent.withOpacity(0.35),
                      cap: tok.accentSecondary,
                    ),
                  ),
                ),
              ),
              // Name chips around the ring; the landed one lights up.
              for (var i = 0; i < n; i++)
                Transform.translate(
                  offset: Offset(
                    math.cos(i * seg - math.pi / 2) * chipRadius,
                    math.sin(i * seg - math.pi / 2) * chipRadius,
                  ),
                  child: _bottleChip(tok, widget.labels[i], _landed == i),
                ),
            ],
          ),
        ),
        SizedBox(height: tok.space('snug')),
        if (_landed != null)
          Padding(
            padding: EdgeInsets.only(bottom: tok.space('tight')),
            child: Text(
              widget.labels[_landed!],
              style: tok.headingStyle('h3', color: tok.accentStrong),
              textAlign: TextAlign.center,
            ),
          ),
        FilledButton(
          onPressed: _spinning ? null : _spin,
          style: FilledButton.styleFrom(backgroundColor: tok.accent),
          child: Text(
            _spinning ? '…' : widget.buttonLabel,
            style: tok.bodyStyle('md', weight: 'semibold', color: tok.onAccent),
          ),
        ),
      ],
    );
  }

  Widget _bottleChip(DesignTokens tok, String label, bool landed) {
    var text = label;
    if (text.length > 12) text = '${text.substring(0, 11)}…';
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      padding: EdgeInsets.symmetric(
        horizontal: tok.space('tight'),
        vertical: tok.space('xtight') * 0.7,
      ),
      decoration: BoxDecoration(
        color: landed ? tok.accent : tok.surfaceAlt,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: landed ? tok.accentStrong : tok.border,
        ),
        boxShadow: landed
            ? [
                BoxShadow(
                  color: tok.accent.withOpacity(0.35),
                  blurRadius: 10,
                ),
              ]
            : null,
      ),
      child: Text(
        text,
        style: tok.bodyStyle(
          'sm',
          weight: 'semibold',
          color: landed ? tok.onAccent : tok.text,
        ),
      ),
    );
  }
}

// A simple glass-bottle silhouette pointing UP (neck at the top), painted in
// theme tokens so it rebrands with the app like everything else: rounded body,
// narrow neck, contrasting cap, and a light shine stripe so it reads as glass.
class _BottlePainter extends CustomPainter {
  final Color body;
  final Color shine;
  final Color cap;

  _BottlePainter({required this.body, required this.shine, required this.cap});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final cx = w / 2;
    final paintBody = Paint()..color = body;

    // Body: lower ~55% of the height, rounded.
    final bodyRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(cx - w * 0.34, h * 0.42, w * 0.68, h * 0.55),
      Radius.circular(w * 0.30),
    );
    canvas.drawRRect(bodyRect, paintBody);

    // Shoulder into the neck.
    final shoulder = Path()
      ..moveTo(cx - w * 0.34, h * 0.50)
      ..quadraticBezierTo(cx - w * 0.30, h * 0.30, cx - w * 0.13, h * 0.24)
      ..lineTo(cx + w * 0.13, h * 0.24)
      ..quadraticBezierTo(cx + w * 0.30, h * 0.30, cx + w * 0.34, h * 0.50)
      ..close();
    canvas.drawPath(shoulder, paintBody);

    // Neck.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(cx - w * 0.13, h * 0.06, w * 0.26, h * 0.22),
        Radius.circular(w * 0.08),
      ),
      paintBody,
    );

    // Cap — the pointer end.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(cx - w * 0.16, 0, w * 0.32, h * 0.08),
        Radius.circular(w * 0.06),
      ),
      Paint()..color = cap,
    );

    // Shine stripe so it reads as glass, not a lozenge.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(cx - w * 0.20, h * 0.50, w * 0.10, h * 0.38),
        Radius.circular(w * 0.06),
      ),
      Paint()..color = shine,
    );
  }

  @override
  bool shouldRepaint(_BottlePainter old) =>
      old.body != body || old.shine != shine || old.cap != cap;
}

// ============================================================================
// VOICE RECORDER VIEW — record (≤maxSeconds), upload via the host, then fire
// onDone({url, duration, mime}). Web records Opus/WebM; native records AAC/M4A.
// ============================================================================
enum _RecState { idle, recording, uploading }

class _VoiceRecorderView extends StatefulWidget {
  final DesignTokens tok;
  final String label;
  final int maxSeconds;
  final Future<String?> Function(List<int> bytes, String mime, String ext)
  onUploadAudio;
  final void Function(Map<String, dynamic> payload) onDone;

  const _VoiceRecorderView({
    required this.tok,
    required this.label,
    required this.maxSeconds,
    required this.onUploadAudio,
    required this.onDone,
  });

  @override
  State<_VoiceRecorderView> createState() => _VoiceRecorderViewState();
}

class _VoiceRecorderViewState extends State<_VoiceRecorderView> {
  final AudioRecorder _rec = AudioRecorder();
  _RecState _state = _RecState.idle;
  int _elapsed = 0;
  Timer? _timer;
  String? _error;

  @override
  void dispose() {
    _timer?.cancel();
    _rec.dispose();
    super.dispose();
  }

  AudioEncoder get _encoder => kIsWeb ? AudioEncoder.opus : AudioEncoder.aacLc;
  String get _mime => kIsWeb ? 'audio/webm' : 'audio/mp4';
  String get _ext => kIsWeb ? 'webm' : 'm4a';

  Future<void> _start() async {
    setState(() => _error = null);
    try {
      if (!await _rec.hasPermission()) {
        setState(() => _error = 'Microphone permission is needed to record.');
        return;
      }
      // Native needs a real file path; web ignores it (records to a blob) but
      // wants a non-empty string, so give it a placeholder.
      String path = 'recording.$_ext';
      if (!kIsWeb) {
        final dir = await getTemporaryDirectory();
        path =
            '${dir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.$_ext';
      }
      await _rec.start(
        RecordConfig(encoder: _encoder, numChannels: 1),
        path: path,
      );
      _elapsed = 0;
      setState(() => _state = _RecState.recording);
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _elapsed += 1);
        if (_elapsed >= widget.maxSeconds) _stop();
      });
    } catch (_) {
      setState(() {
        _error = "Couldn't start recording.";
        _state = _RecState.idle;
      });
    }
  }

  Future<void> _stop() async {
    _timer?.cancel();
    final duration = _elapsed;
    setState(() => _state = _RecState.uploading);
    try {
      final pathOrUrl = await _rec.stop();
      if (pathOrUrl == null || pathOrUrl.isEmpty) {
        _fail('Nothing was recorded.');
        return;
      }
      final bytes = await readRecordingBytes(pathOrUrl);
      if (bytes.isEmpty) {
        _fail('The recording was empty.');
        return;
      }
      final url = await widget.onUploadAudio(bytes, _mime, _ext);
      if (url == null || url.isEmpty) {
        _fail("Couldn't save the recording.");
        return;
      }
      widget.onDone({'url': url, 'duration': duration, 'mime': _mime});
      if (mounted) setState(() => _state = _RecState.idle);
    } catch (_) {
      _fail("Couldn't save the recording.");
    }
  }

  void _fail(String msg) {
    if (mounted) {
      setState(() {
        _state = _RecState.idle;
        _error = msg;
      });
    }
  }

  String _fmt(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    final recording = _state == _RecState.recording;
    final uploading = _state == _RecState.uploading;

    final Widget icon = uploading
        ? SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation(tok.onAccent),
            ),
          )
        : Icon(
            recording ? Icons.stop : Icons.mic,
            color: tok.onAccent,
            size: 22,
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              onTap: uploading ? null : (recording ? _stop : _start),
              child: Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: recording ? tok.toneColor('danger') : tok.accent,
                  shape: BoxShape.circle,
                ),
                child: Center(child: icon),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              uploading
                  ? 'Saving…'
                  : recording
                  ? '${_fmt(_elapsed)} / ${_fmt(widget.maxSeconds)}'
                  : widget.label,
              style: tok.bodyStyle(
                'md',
                color: recording ? tok.toneInk('danger') : tok.text,
              ),
            ),
          ],
        ),
        if (_error != null) ...[
          SizedBox(height: tok.space('xtight')),
          Text(
            _error!,
            style: tok.bodyStyle('sm', color: tok.toneInk('danger')),
          ),
        ],
      ],
    );
  }
}

// ============================================================================
// AUDIO PLAYER VIEW — play/pause + progress for a hosted clip (just_audio),
// with a built-in Report affordance. Loads the URL lazily on first play.
// ============================================================================
class _AudioPlayerView extends StatefulWidget {
  final DesignTokens tok;
  final String url;
  final String title;
  final String durationLabel;
  final VoidCallback? onReport;

  const _AudioPlayerView({
    required this.tok,
    required this.url,
    required this.title,
    required this.durationLabel,
    this.onReport,
  });

  @override
  State<_AudioPlayerView> createState() => _AudioPlayerViewState();
}

class _AudioPlayerViewState extends State<_AudioPlayerView> {
  final ja.AudioPlayer _player = ja.AudioPlayer();
  bool _loaded = false;
  bool _loadFailed = false;

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  Future<void> _ensureLoaded() async {
    if (_loaded || _loadFailed) return;
    try {
      await _player.setUrl(widget.url);
      _loaded = true;
    } catch (_) {
      _loadFailed = true;
      if (mounted) setState(() {});
    }
  }

  Future<void> _toggle() async {
    await _ensureLoaded();
    if (_loadFailed) return;
    if (_player.playing) {
      await _player.pause();
    } else {
      if (_player.processingState == ja.ProcessingState.completed) {
        await _player.seek(Duration.zero);
      }
      _player.play(); // not awaited — let the UI reflect "playing" immediately
    }
    if (mounted) setState(() {});
  }

  String _fmt(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    if (_loadFailed) {
      return Row(
        children: [
          Icon(Icons.error_outline, size: 18, color: tok.textMuted),
          const SizedBox(width: 8),
          Text(
            'Audio unavailable',
            style: tok.bodyStyle('sm', color: tok.textMuted),
          ),
        ],
      );
    }
    return Container(
      padding: tok.pad('snug'),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('control'),
      ),
      child: Row(
        children: [
          StreamBuilder<ja.PlayerState>(
            stream: _player.playerStateStream,
            builder: (context, snap) {
              final playing = snap.data?.playing ?? false;
              final loading =
                  snap.data?.processingState == ja.ProcessingState.loading ||
                  snap.data?.processingState == ja.ProcessingState.buffering;
              return GestureDetector(
                onTap: _toggle,
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: tok.accent,
                    shape: BoxShape.circle,
                  ),
                  child: loading
                      ? Padding(
                          padding: const EdgeInsets.all(11),
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation(tok.onAccent),
                          ),
                        )
                      : Icon(
                          playing ? Icons.pause : Icons.play_arrow,
                          color: tok.onAccent,
                        ),
                ),
              );
            },
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.title.isNotEmpty)
                  Text(
                    widget.title,
                    style: tok.bodyStyle('sm', weight: 'semibold'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                StreamBuilder<Duration>(
                  stream: _player.positionStream,
                  builder: (context, snap) {
                    final pos = snap.data ?? Duration.zero;
                    final total = _player.duration ?? Duration.zero;
                    final frac = total.inMilliseconds == 0
                        ? 0.0
                        : (pos.inMilliseconds / total.inMilliseconds).clamp(
                            0.0,
                            1.0,
                          );
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: frac,
                            minHeight: 4,
                            backgroundColor: tok.hairline,
                            valueColor: AlwaysStoppedAnimation(tok.accent),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          (widget.durationLabel.isNotEmpty &&
                                  total == Duration.zero)
                              ? widget.durationLabel
                              : '${_fmt(pos)} / ${_fmt(total)}',
                          style: tok.bodyStyle('xs', color: tok.textMuted),
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
          if (widget.onReport != null)
            PopupMenuButton<String>(
              tooltip: 'More',
              icon: Icon(Icons.more_horiz, size: 18, color: tok.textMuted),
              onSelected: (_) => widget.onReport!(),
              itemBuilder: (_) => const [
                PopupMenuItem<String>(value: 'report', child: Text('Report')),
              ],
            ),
        ],
      ),
    );
  }
}
