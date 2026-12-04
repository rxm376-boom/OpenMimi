part of '../ast_renderer.dart';

// Private widgets behind inputs and interaction: video, scanner, signature, calendar, map, comments, cells.
// Split out of ast_renderer.dart (CLEANUP-PLAN, section 7). Same library: private
// names are shared, and imports live in ast_renderer.dart.

class _VideoAddView extends StatefulWidget {
  final DesignTokens tok;
  final double height;
  final String label;
  final String poster;
  final String normalizedBind;
  final Future<Map<String, String>?> Function()? onUploadVideo;
  final void Function(String actionId, dynamic payload)? onAction;
  final VoidCallback? onExit;

  const _VideoAddView({
    required this.tok,
    required this.height,
    required this.label,
    required this.poster,
    required this.normalizedBind,
    required this.onUploadVideo,
    required this.onAction,
    this.onExit,
  });

  @override
  State<_VideoAddView> createState() => _VideoAddViewState();
}

class _VideoAddViewState extends State<_VideoAddView> {
  final TextEditingController _link = TextEditingController();
  bool _uploading = false;
  bool _linkMode = false;

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  void _write(String url) {
    if (url.trim().isEmpty) return;
    // Owner-only durable write — a video is owner content, so it goes through the
    // gated owner-field path (persisted to $state), not the open update_input.
    widget.onAction?.call('__owner_field_update__', {
      'key': widget.normalizedBind,
      'value': url.trim(),
    });
    widget.onExit?.call();
  }

  Future<void> _upload() async {
    if (widget.onUploadVideo == null) return;
    setState(() => _uploading = true);
    final res = await widget.onUploadVideo!.call();
    if (!mounted) return;
    setState(() => _uploading = false);
    _write(res?['playback_url'] ?? '');
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    return ClipRRect(
      borderRadius: tok.brFor('card'),
      child: Container(
        height: widget.height,
        width: double.infinity,
        color: tok.surfaceInset,
        padding: EdgeInsets.all(tok.space('normal')),
        child: Center(
          child: _uploading
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(),
                    SizedBox(height: tok.space('snug')),
                    Text(
                      'Preparing video…',
                      style: tok.bodyStyle('sm', color: tok.textMuted),
                    ),
                  ],
                )
              : _linkMode
              ? ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: _link,
                        autofocus: true,
                        style: tok.bodyStyle('sm'),
                        decoration: InputDecoration(
                          hintText: 'Paste a YouTube or video link',
                          filled: true,
                          fillColor: tok.surface,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                      SizedBox(height: tok.space('snug')),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          TextButton(
                            onPressed: () => setState(() => _linkMode = false),
                            child: const Text('Cancel'),
                          ),
                          SizedBox(width: tok.space('tight')),
                          FilledButton(
                            onPressed: () => _write(_link.text),
                            child: const Text('Add'),
                          ),
                        ],
                      ),
                    ],
                  ),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.video_call_outlined,
                      size: 44,
                      color: tok.accentInk,
                    ),
                    SizedBox(height: tok.space('tight')),
                    Text(
                      widget.label,
                      textAlign: TextAlign.center,
                      style: tok.bodyStyle(
                        'sm',
                        weight: 'semibold',
                        color: tok.textMuted,
                      ),
                    ),
                    SizedBox(height: tok.space('snug')),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: tok.space('tight'),
                      runSpacing: tok.space('tight'),
                      children: [
                        if (widget.onUploadVideo != null)
                          FilledButton.icon(
                            onPressed: _upload,
                            icon: const Icon(Icons.upload, size: 18),
                            label: const Text('Upload video'),
                          ),
                        OutlinedButton.icon(
                          onPressed: () => setState(() => _linkMode = true),
                          icon: const Icon(Icons.link, size: 18),
                          label: const Text('Paste a link'),
                        ),
                        if (widget.onExit != null)
                          TextButton(
                            onPressed: widget.onExit,
                            child: const Text('Cancel'),
                          ),
                      ],
                    ),
                    SizedBox(height: tok.space('tight')),
                    Text(
                      'Plays on any device',
                      style: tok.bodyStyle('sm', color: tok.textFaint),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

// Camera barcode/QR scanner (mobile_scanner). Scans once, reports the raw code,
// then latches so a single mount fires a single scan.
class _ScannerView extends StatefulWidget {
  final DesignTokens tok;
  final double height;
  final void Function(String code) onScan;
  const _ScannerView({
    required this.tok,
    required this.height,
    required this.onScan,
  });

  @override
  State<_ScannerView> createState() => _ScannerViewState();
}

class _ScannerViewState extends State<_ScannerView> {
  final MobileScannerController _controller = MobileScannerController();
  final TextEditingController _manualCtrl = TextEditingController();
  String? _last;
  bool _done = false;
  // CAPABILITY LAYER (Phase 7): the AST OFFERS a scan; the renderer picks the
  // real camera OR a graceful fallback from actual device state. On web (camera
  // scanning is unreliable) we go straight to manual entry; on a device that
  // can't scan (no camera / denied), the "Enter code manually" affordance is the
  // fallback. Availability is never a synced $state value — it's decided here.
  bool _manual = kIsWeb;

  @override
  void dispose() {
    _controller.dispose();
    _manualCtrl.dispose();
    super.dispose();
  }

  void _submitManual() {
    final code = _manualCtrl.text.trim();
    if (code.isEmpty || _done) return;
    _done = true;
    widget.onScan(code);
  }

  Widget _manualEntry(DesignTokens tok) {
    return Container(
      height: widget.height,
      padding: EdgeInsets.all(tok.space('normal')),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('card'),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(Icons.keyboard_alt_outlined, size: 28, color: tok.textMuted),
          SizedBox(height: tok.space('tight')),
          Text(
            'Enter the code',
            textAlign: TextAlign.center,
            style: TextStyle(color: tok.textMuted, fontSize: 13),
          ),
          SizedBox(height: tok.space('normal')),
          TextField(
            controller: _manualCtrl,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submitManual(),
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              isDense: true,
              hintText: 'Code',
            ),
          ),
          SizedBox(height: tok.space('tight')),
          FilledButton(onPressed: _submitManual, child: const Text('Submit')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    if (_manual) return _manualEntry(tok);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: tok.brFor('card'),
          child: SizedBox(
            height: widget.height,
            child: MobileScanner(
              controller: _controller,
              onDetect: (capture) {
                if (_done) return;
                if (capture.barcodes.isEmpty) return;
                final raw = capture.barcodes.first.rawValue;
                if (raw == null || raw.isEmpty || raw == _last) return;
                _last = raw;
                _done = true;
                widget.onScan(raw);
              },
            ),
          ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () => setState(() => _manual = true),
            icon: const Icon(Icons.keyboard_alt_outlined, size: 16),
            label: const Text('Enter code manually'),
          ),
        ),
      ],
    );
  }
}

// Signature capture (signature package). Save exports a PNG data-URL.
class _SignatureView extends StatefulWidget {
  final DesignTokens tok;
  final double height;
  final void Function(String dataUrl) onSaved;
  const _SignatureView({
    required this.tok,
    required this.height,
    required this.onSaved,
  });

  @override
  State<_SignatureView> createState() => _SignatureViewState();
}

class _SignatureViewState extends State<_SignatureView> {
  late final SignatureController _controller;

  @override
  void initState() {
    super.initState();
    _controller = SignatureController(
      penStrokeWidth: 2.5,
      penColor: widget.tok.textStrong,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final bytes = await _controller.toPngBytes();
    if (bytes == null) return;
    widget.onSaved('data:image/png;base64,${base64Encode(bytes)}');
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: tok.brFor('card'),
          child: Signature(
            controller: _controller,
            height: widget.height,
            backgroundColor: tok.surfaceInset,
          ),
        ),
        SizedBox(height: tok.space('tight')),
        // RENDER-PLAN: Clear at the start, Save at the end — and Save under
        // Clear when the two do not fit on one line.
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: tok.space('tight'),
          children: [
            TextButton.icon(
              onPressed: () => _controller.clear(),
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Clear'),
            ),
            FilledButton.icon(
              onPressed: _save,
              icon: const Icon(Icons.check, size: 16),
              label: const Text('Save signature'),
            ),
          ],
        ),
      ],
    );
  }
}

// table_calendar-backed month view for Calendar variant:"month". Owns the
// focused/selected-day state (the stateless render tree can't), themes the grid
// from the design tokens, shows marker dots per day, and lists the selected
// day's events below. Tapping an event fires the node's action_id with the row.
class _CalendarMonthView extends StatefulWidget {
  final DesignTokens tok;
  final Map<DateTime, List<_CalEvent>> byDay;
  final List<Map> undated;
  final String titleKey;
  final String? subtitleKey;
  final String? actionId;
  final void Function(String actionId, dynamic payload)? onAction;

  /// Resolves a title/subtitle spec against a given row (accepts $item bindings,
  /// formatter pipes, or bare field keys) — supplied by the host _RenderNode so
  /// the month view can resolve text the same way the rest of the tree does.
  final String Function(Map rec, String? spec) cellText;

  const _CalendarMonthView({
    required this.tok,
    required this.byDay,
    required this.undated,
    required this.titleKey,
    required this.subtitleKey,
    required this.actionId,
    required this.onAction,
    required this.cellText,
  });

  @override
  State<_CalendarMonthView> createState() => _CalendarMonthViewState();
}

class _CalendarMonthViewState extends State<_CalendarMonthView> {
  late DateTime _focused;
  late DateTime _selected;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _focused = DateTime(now.year, now.month, now.day);
    _selected = _focused;
  }

  List<_CalEvent> _eventsOn(DateTime day) =>
      widget.byDay[DateTime(day.year, day.month, day.day)] ?? const [];

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    final selectedEvents = _eventsOn(_selected);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TableCalendar<_CalEvent>(
          firstDay: DateTime.utc(2000, 1, 1),
          lastDay: DateTime.utc(2100, 12, 31),
          focusedDay: _focused,
          currentDay: DateTime.now(),
          calendarFormat: CalendarFormat.month,
          availableCalendarFormats: const {CalendarFormat.month: 'Month'},
          startingDayOfWeek: StartingDayOfWeek.monday,
          selectedDayPredicate: (d) => isSameDay(_selected, d),
          eventLoader: _eventsOn,
          onDaySelected: (selected, focused) {
            setState(() {
              _selected = selected;
              _focused = focused;
            });
          },
          onPageChanged: (focused) => _focused = focused,
          headerStyle: HeaderStyle(
            formatButtonVisible: false,
            titleCentered: true,
            titleTextStyle: tok.bodyStyle('md', weight: 'semibold'),
            leftChevronIcon: Icon(Icons.chevron_left, color: tok.text),
            rightChevronIcon: Icon(Icons.chevron_right, color: tok.text),
          ),
          daysOfWeekStyle: DaysOfWeekStyle(
            weekdayStyle: tok.bodyStyle('sm', color: tok.textFaint),
            weekendStyle: tok.bodyStyle('sm', color: tok.textFaint),
          ),
          calendarStyle: CalendarStyle(
            outsideDaysVisible: false,
            defaultTextStyle: tok.bodyStyle('sm', color: tok.text),
            weekendTextStyle: tok.bodyStyle('sm', color: tok.text),
            todayDecoration: BoxDecoration(
              color: tok.accent.withOpacity(0.15),
              shape: BoxShape.circle,
            ),
            todayTextStyle: tok.bodyStyle(
              'sm',
              weight: 'semibold',
              color: tok.textStrong,
            ),
            selectedDecoration: BoxDecoration(
              color: tok.accent,
              shape: BoxShape.circle,
            ),
            selectedTextStyle: tok.bodyStyle(
              'sm',
              weight: 'semibold',
              color: tok.onAccent,
            ),
            markerDecoration: BoxDecoration(
              color: tok.accent,
              shape: BoxShape.circle,
            ),
            markersMaxCount: 3,
          ),
        ),
        SizedBox(height: tok.space('snug')),
        ...selectedEvents.map(
          (ev) => _rowShell(
            tok,
            widget.cellText(ev.rec, widget.titleKey),
            widget.subtitleKey == null
                ? ''
                : widget.cellText(ev.rec, widget.subtitleKey),
            ev.rec,
          ),
        ),
        if (selectedEvents.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: tok.space('snug')),
            child: Text(
              'No events on this day.',
              style: tok.bodyStyle('sm', color: tok.textFaint),
            ),
          ),
        if (widget.undated.isNotEmpty) ...[
          SizedBox(height: tok.space('snug')),
          Text(
            'Undated',
            style: tok.bodyStyle(
              'sm',
              weight: 'semibold',
              color: tok.textFaint,
            ),
          ),
          ...widget.undated.map(
            (r) => _rowShell(
              tok,
              widget.cellText(r, widget.titleKey),
              widget.subtitleKey == null
                  ? ''
                  : widget.cellText(r, widget.subtitleKey),
              r,
            ),
          ),
        ],
      ],
    );
  }

  Widget _rowShell(DesignTokens tok, String title, String subtitle, Map rec) {
    final row = Container(
      margin: EdgeInsets.only(bottom: tok.space('tight')),
      padding: EdgeInsets.all(tok.space('snug')),
      decoration: BoxDecoration(
        color: tok.surface,
        borderRadius: tok.brFor('control'),
        border: Border.all(color: tok.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: tok.bodyStyle('md', weight: 'semibold')),
          if (subtitle.isNotEmpty)
            Text(subtitle, style: tok.bodyStyle('sm', color: tok.textFaint)),
        ],
      ),
    );
    if (widget.actionId == null) return row;
    return InkWell(
      onTap: () => widget.onAction?.call(widget.actionId!, rec),
      child: row,
    );
  }
}

// Interactive map view: Geoapify tiles via our proxy, marker + you-are-here
// layers, attribution, Directions deep-link, and a graceful tile-failure note
// that keeps the last-loaded tiles on screen (never swaps to a different map).
class _MapView extends StatefulWidget {
  final double height;
  final String tileUrl;
  final List<Marker> markers;
  final LatLng? me;
  final Color meColor;
  final Color accent;
  final Color surface;
  final Color textColor;
  final BorderRadius radius;
  final List<LatLng> points;
  final LatLng? directionsTarget;
  final String? droppedNote;

  /// When set (MapPicker), a tap anywhere on the map reports its coordinate.
  /// Null for plain Maps — zero behavioral change.
  final void Function(LatLng)? onTapPoint;

  const _MapView({
    required this.height,
    required this.tileUrl,
    required this.markers,
    required this.me,
    required this.meColor,
    required this.accent,
    required this.surface,
    required this.textColor,
    required this.radius,
    required this.points,
    required this.directionsTarget,
    required this.droppedNote,
    this.onTapPoint,
  });

  @override
  State<_MapView> createState() => _MapViewState();
}

class _MapViewState extends State<_MapView> {
  bool _tilesFailed = false;
  final MapController _controller = MapController();

  void _onTileError() {
    if (_tilesFailed || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _tilesFailed = true);
    });
  }

  void _zoomBy(double delta) {
    final cam = _controller.camera;
    final z = (cam.zoom + delta).clamp(2.0, 19.0);
    _controller.move(cam.center, z);
  }

  Widget _zoomButton(IconData icon, VoidCallback onTap) {
    return Material(
      color: widget.surface.withOpacity(0.95),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 34,
          height: 34,
          child: Icon(icon, size: 20, color: widget.textColor),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final me = widget.me;
    final markers = <Marker>[
      ...widget.markers,
      if (me != null)
        Marker(
          point: me,
          width: 22,
          height: 22,
          alignment: Alignment.center,
          child: Container(
            decoration: BoxDecoration(
              color: widget.meColor,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 3),
              boxShadow: const [
                BoxShadow(color: Color(0x33000000), blurRadius: 4),
              ],
            ),
          ),
        ),
    ];

    final fit = widget.points.length > 1
        ? CameraFit.coordinates(
            coordinates: widget.points,
            padding: const EdgeInsets.all(48),
            maxZoom: 16,
          )
        : null;
    // Center on the content; only fall back to the device location when there
    // are no content markers at all (a pure "where am I" map).
    final center = widget.points.isNotEmpty
        ? widget.points.first
        : (widget.me ?? const LatLng(0, 0));

    return ClipRRect(
      borderRadius: widget.radius,
      child: SizedBox(
        height: widget.height,
        child: Stack(
          children: [
            FlutterMap(
              mapController: _controller,
              options: MapOptions(
                initialCameraFit: fit,
                initialCenter: center,
                initialZoom: 14,
                minZoom: 2,
                maxZoom: 19,
                onTap: widget.onTapPoint == null
                    ? null
                    : (_, point) => widget.onTapPoint!(point),
                // On WEB, drop scroll-wheel zoom so the wheel scrolls the PAGE
                // (the map sits inside the app's scroll view) — zoom is via the
                // +/- buttons or double-tap. On native, full gestures incl. pinch.
                interactionOptions: InteractionOptions(
                  flags: kIsWeb
                      ? InteractiveFlag.all & ~InteractiveFlag.scrollWheelZoom
                      : InteractiveFlag.all,
                ),
              ),
              children: [
                TileLayer(
                  urlTemplate: widget.tileUrl,
                  userAgentPackageName: 'com.mimi.autogenesis',
                  maxNativeZoom: 19,
                  tileProvider: NetworkTileProvider(),
                  errorTileCallback: (tile, error, stackTrace) =>
                      _onTileError(),
                ),
                MarkerLayer(markers: markers),
                RichAttributionWidget(
                  alignment: AttributionAlignment.bottomLeft,
                  attributions: [
                    TextSourceAttribution('© OpenStreetMap'),
                    TextSourceAttribution('Geoapify'),
                  ],
                ),
              ],
            ),
            // Always-available zoom controls (work on web where scroll-wheel
            // zoom is off, and as a clear affordance on touch).
            Positioned(
              right: 10,
              top: 10,
              child: Column(
                children: [
                  _zoomButton(Icons.add, () => _zoomBy(1)),
                  const SizedBox(height: 6),
                  _zoomButton(Icons.remove, () => _zoomBy(-1)),
                ],
              ),
            ),
            if (_tilesFailed)
              Positioned(
                left: 8,
                right: 8,
                top: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: widget.surface.withOpacity(0.95),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0x22000000)),
                  ),
                  child: Text(
                    'Maps temporarily unavailable – showing the last view. Try again later.',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: widget.textColor,
                    ),
                  ),
                ),
              ),
            if (widget.droppedNote != null)
              Positioned(
                left: 8,
                bottom: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: widget.surface.withOpacity(0.92),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    widget.droppedNote!,
                    style: TextStyle(fontSize: 11, color: widget.textColor),
                  ),
                ),
              ),
            if (widget.directionsTarget != null)
              Positioned(
                right: 10,
                bottom: 10,
                child: Material(
                  color: widget.accent,
                  borderRadius: BorderRadius.circular(24),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(24),
                    onTap: () {
                      final tgt = widget.directionsTarget!;
                      openExternalUrl(
                        'https://www.google.com/maps/dir/?api=1&destination=${tgt.latitude},${tgt.longitude}',
                      );
                    },
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.directions, size: 18, color: DesignTokens.inkOn(widget.accent)),
                          SizedBox(width: 6),
                          Text(
                            'Directions',
                            style: TextStyle(
                              color: DesignTokens.inkOn(widget.accent),
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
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

class _EdgeFadeHScroll extends StatefulWidget {
  final Widget child;
  final double fade;
  const _EdgeFadeHScroll({required this.child, this.fade = 28});

  @override
  State<_EdgeFadeHScroll> createState() => _EdgeFadeHScrollState();
}

class _EdgeFadeHScrollState extends State<_EdgeFadeHScroll> {
  final ScrollController _ctrl = ScrollController();
  bool _left = false;
  bool _right = false;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_recompute);
    WidgetsBinding.instance.addPostFrameCallback((_) => _recompute());
  }

  @override
  void dispose() {
    _ctrl.removeListener(_recompute);
    _ctrl.dispose();
    super.dispose();
  }

  void _recompute() {
    if (!_ctrl.hasClients) return;
    final p = _ctrl.position;
    final left = p.pixels > p.minScrollExtent + 1;
    final right = p.pixels < p.maxScrollExtent - 1;
    if (left != _left || right != _right) {
      setState(() {
        _left = left;
        _right = right;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // Recompute when metrics change without a scroll (content loads, rotation).
    final scroller = NotificationListener<ScrollMetricsNotification>(
      onNotification: (_) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _recompute());
        return false;
      },
      child: SingleChildScrollView(
        controller: _ctrl,
        scrollDirection: Axis.horizontal,
        child: widget.child,
      ),
    );

    // Nothing overflows → no fade, plain scroller (also the desktop/wide case).
    if (!_left && !_right) return scroller;

    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (rect) {
        final w = (widget.fade / rect.width).clamp(0.0, 0.45);
        return LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            _left ? Colors.transparent : Colors.black,
            Colors.black,
            Colors.black,
            _right ? Colors.transparent : Colors.black,
          ],
          stops: [0.0, w, 1.0 - w, 1.0],
        ).createShader(rect);
      },
      child: scroller,
    );
  }
}

class _HoverRow extends StatefulWidget {
  final Color? baseColor;
  final Color hoverColor;
  final Widget child;
  const _HoverRow({
    this.baseColor,
    required this.hoverColor,
    required this.child,
  });

  @override
  State<_HoverRow> createState() => _HoverRowState();
}

class _HoverRowState extends State<_HoverRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 90),
        color: _hovered ? widget.hoverColor : widget.baseColor,
        child: widget.child,
      ),
    );
  }
}

// ============================================================================
// PRESSABLE — ephemeral hover/press wrapper (renderer-owned, AST-invisible)
// ============================================================================

// Threaded comments widget backing the CommentThread component. Self-contained:
// owns its composer controllers + which comment is being replied to; builds the
// tree from parent_id and fires the app's post/delete actions.
class _CommentThreadWidget extends StatefulWidget {
  const _CommentThreadWidget({
    required this.tok,
    required this.comments,
    required this.postId,
    required this.parentField,
    required this.nameField,
    required this.bodyField,
    required this.callerId,
    required this.isOwner,
    required this.addAction,
    required this.deleteAction,
    required this.placeholder,
    required this.onAction,
  });

  final DesignTokens tok;
  final List<Map> comments;
  final String postId;
  final String parentField;
  final String nameField;
  final String bodyField;
  final String callerId;
  final bool isOwner;
  final String? addAction;
  final String? deleteAction;
  final String placeholder;
  final void Function(String, dynamic)? onAction;

  @override
  State<_CommentThreadWidget> createState() => _CommentThreadWidgetState();
}

class _CommentThreadWidgetState extends State<_CommentThreadWidget> {
  final _newCtrl = TextEditingController();
  final _replyCtrl = TextEditingController();
  String? _replyingTo;

  static const Color _danger = Color(0xFFD1453B);

  @override
  void dispose() {
    _newCtrl.dispose();
    _replyCtrl.dispose();
    super.dispose();
  }

  void _submitNew() {
    final body = _newCtrl.text.trim();
    if (body.isEmpty || widget.addAction == null) return;
    widget.onAction?.call(widget.addAction!, {
      'post_id': widget.postId,
      'parent_id': '',
      'body': body,
    });
    _newCtrl.clear();
    setState(() {});
  }

  void _submitReply(String parentId) {
    final body = _replyCtrl.text.trim();
    if (body.isEmpty || widget.addAction == null) return;
    widget.onAction?.call(widget.addAction!, {
      'post_id': widget.postId,
      'parent_id': parentId,
      'body': body,
    });
    _replyCtrl.clear();
    setState(() => _replyingTo = null);
  }

  Map<String, List<Map>> _byParent() {
    final map = <String, List<Map>>{};
    for (final c in widget.comments) {
      final p = '${c[widget.parentField] ?? ''}';
      (map[p] ??= []).add(c);
    }
    return map;
  }

  @override
  Widget build(BuildContext context) {
    final tok = widget.tok;
    final byParent = _byParent();
    final roots = byParent[''] ?? const <Map>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _composer(tok, _newCtrl, widget.placeholder, _submitNew),
        SizedBox(height: tok.space('normal')),
        if (roots.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: tok.space('snug')),
            child: Text('Be the first to comment.',
                style: tok.bodyStyle('sm', color: tok.textMuted)),
          )
        else
          for (final c in roots) ..._renderComment(tok, c, byParent, 0),
      ],
    );
  }

  List<Widget> _renderComment(
      DesignTokens tok, Map c, Map<String, List<Map>> byParent, int depth) {
    final id = '${c['id'] ?? ''}';
    final name = '${c[widget.nameField] ?? ''}';
    final body = '${c[widget.bodyField] ?? ''}';
    final createdBy = '${c['created_by'] ?? ''}';
    final canDelete = widget.deleteAction != null &&
        (widget.isOwner ||
            (widget.callerId.isNotEmpty && createdBy == widget.callerId));
    final indent = depth.clamp(0, 3) * 16.0;
    final kids = byParent[id] ?? const <Map>[];

    return [
      Padding(
        padding: EdgeInsets.only(left: indent, bottom: tok.space('snug')),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Flexible(
                  child: Text(name.isEmpty ? 'Someone' : name,
                      overflow: TextOverflow.ellipsis,
                      style: tok.bodyStyle('sm',
                          weight: 'semibold', color: tok.textStrong)),
                ),
                SizedBox(width: tok.space('tight')),
                Text(_relTime('${c['created_at'] ?? ''}'),
                    style: tok.bodyStyle('sm', color: tok.textMuted)),
              ],
            ),
            SizedBox(height: tok.space('xtight')),
            Text(body, style: tok.bodyStyle('md', color: tok.textStrong)),
            SizedBox(height: tok.space('xtight')),
            Row(
              children: [
                if (widget.addAction != null)
                  _linkButton(
                      tok, _replyingTo == id ? 'Cancel' : 'Reply', () {
                    setState(() {
                      _replyingTo = _replyingTo == id ? null : id;
                      _replyCtrl.clear();
                    });
                  }),
                if (canDelete) ...[
                  SizedBox(width: tok.space('snug')),
                  _linkButton(tok, 'Delete',
                      () => widget.onAction?.call(widget.deleteAction!, id),
                      danger: true),
                ],
              ],
            ),
            if (_replyingTo == id) ...[
              SizedBox(height: tok.space('tight')),
              _composer(tok, _replyCtrl, 'Reply…', () => _submitReply(id)),
            ],
          ],
        ),
      ),
      for (final k in kids) ..._renderComment(tok, k, byParent, depth + 1),
    ];
  }

  Widget _composer(DesignTokens tok, TextEditingController ctrl, String hint,
      VoidCallback onSend) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: TextField(
            controller: ctrl,
            minLines: 1,
            maxLines: 4,
            style: tok.bodyStyle('md', color: tok.textStrong),
            decoration: InputDecoration(
              hintText: hint,
              isDense: true,
              border: OutlineInputBorder(borderRadius: tok.brFor('card')),
              contentPadding: tok.padSymmetric(h: 'snug', v: 'tight'),
            ),
            onSubmitted: (_) => onSend(),
          ),
        ),
        SizedBox(width: tok.space('tight')),
        IconButton(
          onPressed: onSend,
          icon: Icon(Icons.send, color: tok.accentInk, size: 20),
        ),
      ],
    );
  }

  Widget _linkButton(DesignTokens tok, String label, VoidCallback onTap,
      {bool danger = false}) {
    return InkWell(
      onTap: onTap,
      child: Text(label,
          style: tok.bodyStyle('sm',
              weight: 'semibold', color: danger ? _danger : tok.accentInk)),
    );
  }

  String _relTime(String iso) {
    final d = DateTime.tryParse(iso);
    if (d == null) return '';
    final diff = DateTime.now().difference(d);
    if (diff.inSeconds < 60) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m';
    if (diff.inHours < 24) return '${diff.inHours}h';
    if (diff.inDays < 7) return '${diff.inDays}d';
    return '${(diff.inDays / 7).floor()}w';
  }
}

class _Pressable extends StatefulWidget {
  final EphemeralStore ephemeral;
  final String pathKey;
  final VoidCallback? onTap;
  final Widget Function(bool pressed, bool hovered) builder;

  const _Pressable({
    required this.ephemeral,
    required this.pathKey,
    required this.onTap,
    required this.builder,
  });

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _pressed = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: widget.onTap == null
          ? MouseCursor.defer
          : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        // OPAQUE, not the default deferToChild. deferToChild makes only the
        // child's own painted box hittable — for a Text that is the glyph
        // boxes, so a tap in the leading between two wrapped lines, in the
        // trailing space after the last word, or in any padding the builder
        // adds MISSES this recognizer entirely.
        //
        // Harmless on desktop, where nothing else wants that tap. On TOUCH it
        // broke tap-to-edit outright: _NodeOps._buildCompact (and only the
        // compact path — the wide path is a MouseRegion with no tap
        // recognizer) wraps every block in a translucent GestureDetector that
        // toggles block selection. Any tap that slipped past the glyphs fell
        // through to that ancestor, so aiming at a paragraph mostly toggled
        // the block instead of opening the editor. Opaque keeps the whole
        // pressable box in the arena, where the inner recognizer — added
        // first, because hit-testing runs deepest-first — wins as intended.
        //
        // Gated on onTap: _Pressable also wraps disabled affordances, and an
        // inert one must keep falling through rather than start swallowing
        // taps meant for whatever sits behind it.
        behavior: widget.onTap == null
            ? HitTestBehavior.deferToChild
            : HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        // Universal tactile feedback: a subtle press-shrink and (on web/desktop)
        // a hover-lift, applied to every pressable (cards, buttons, rows) without
        // each builder having to opt in. Makes the UI feel responsive and alive.
        child: AnimatedScale(
          scale: widget.onTap == null
              ? 1.0
              : (_pressed ? 0.97 : (_hovered ? 1.012 : 1.0)),
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: widget.builder(_pressed, _hovered),
        ),
      ),
    );
  }
}

// ============================================================================
// INLINE CELL EDITOR — tap-to-edit text field used by Table inline edit and
// the EditInline component. Owns its own controller/focus so the value
// survives the parent rebuilds that ephemeral changes trigger.
// ============================================================================
class _InlineCellEditor extends StatefulWidget {
  final String initial;
  final TextStyle? style;
  final void Function(String) onSubmit;
  final VoidCallback onCancel;
  final bool multiline;
  final bool autofocus;
  final TextAlign textAlign;

  const _InlineCellEditor({
    super.key,
    required this.initial,
    required this.onSubmit,
    required this.onCancel,
    this.style,
    this.multiline = false,
    this.autofocus = true,
    this.textAlign = TextAlign.start,
  });

  @override
  State<_InlineCellEditor> createState() => _InlineCellEditorState();
}

class _InlineCellEditorState extends State<_InlineCellEditor> {
  late final TextEditingController _c = TextEditingController(
    text: widget.initial,
  );
  final FocusNode _f = FocusNode();
  bool _committed = false;
  bool _hadFocus = false;

  @override
  void initState() {
    super.initState();
    _f.addListener(_onFocus);
    if (widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _f.requestFocus();
      });
    }
  }

  // Leaving the field keeps the words. Return and a tap outside were the only
  // ways to save, and neither covers the rest (walk, Oct 1 2026): Escape, a
  // tap on another open field (text fields share one tap group, so it is not
  // "outside"), a style sheet opened from the block's toolbar. Each left the
  // words in a box the host could see and nothing ever saved.
  void _onFocus() {
    if (_f.hasFocus) {
      _hadFocus = true;
    } else if (_hadFocus && !_committed) {
      _commit();
    }
  }

  @override
  void dispose() {
    _f.removeListener(_onFocus);
    _c.dispose();
    _f.dispose();
    super.dispose();
  }

  // Unchanged words are not an edit (walk, Journey 35: tapping the name and
  // tapping away counted as a change waiting for Save).
  void _commit() {
    if (_committed) return;
    _committed = true;
    if (_c.text == widget.initial) {
      widget.onCancel();
    } else {
      widget.onSubmit(_c.text);
    }
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _c,
      focusNode: _f,
      style: widget.style,
      textAlign: widget.textAlign,
      minLines: 1,
      // A one-line field still WRAPS: a huge heading turned into one line that
      // scrolled out of view on a device (walk, Journey 35). Return still
      // saves – the keyboard is a text one, not a multiline one.
      maxLines: widget.multiline ? 5 : null,
      keyboardType: widget.multiline ? TextInputType.multiline : TextInputType.text,
      textInputAction: widget.multiline
          ? TextInputAction.newline
          : TextInputAction.done,
      decoration: const InputDecoration(
        isDense: true,
        contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        border: OutlineInputBorder(),
      ),
      onSubmitted: (_) => _commit(),
      // Tapping away commits the edit (rather than silently discarding it).
      onTapOutside: (_) {
        if (!_committed) _commit();
      },
    );
  }
}

// ============================================================================
// COLUMN FILTER FIELD — a persistent per-column filter input. Stateful so its
// controller/focus survive the rebuilds its own onChanged triggers.
// ============================================================================
class _ColumnFilterField extends StatefulWidget {
  final String initial;
  final TextStyle? style;
  final ValueChanged<String> onChanged;

  const _ColumnFilterField({
    super.key,
    required this.initial,
    required this.onChanged,
    this.style,
  });

  @override
  State<_ColumnFilterField> createState() => _ColumnFilterFieldState();
}

class _ColumnFilterFieldState extends State<_ColumnFilterField> {
  late final TextEditingController _c = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _c,
      style: widget.style,
      decoration: InputDecoration(
        isDense: true,
        hintText: 'Filter',
        prefixIcon: const Icon(Icons.search, size: 14),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 26,
          minHeight: 26,
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        border: const OutlineInputBorder(),
        suffixIcon: _c.text.isEmpty
            ? null
            : InkWell(
                onTap: () {
                  _c.clear();
                  widget.onChanged('');
                },
                child: const Icon(Icons.close, size: 14),
              ),
        suffixIconConstraints: const BoxConstraints(
          minWidth: 26,
          minHeight: 26,
        ),
      ),
      onChanged: (v) {
        widget.onChanged(v);
        setState(() {}); // refresh the clear-button affordance
      },
    );
  }
}
