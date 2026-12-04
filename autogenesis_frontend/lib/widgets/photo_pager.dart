// ONE WAY TO GO FROM ONE PHOTO TO THE NEXT, everywhere a photo opens full size.
//
// Before this, the album viewer and the memory view were PageViews — which on
// the web and desktop do not answer a mouse drag at all, so on a laptop they
// were a single picture with no way on — and the page's own photo drop and the
// PhotoGallery component opened ONE photo in a dialog with no next at all. A
// set of pictures from a night reads as a post only when you can move through
// it, so every surface goes through this one widget:
//
//   * swipe on a touch device, and a mouse / trackpad drag everywhere else;
//   * ‹ › buttons at the edges when there is room for them (wide screens);
//   * the ← / → keys.
//
// ZOOM, THE WAY EVERY PHOTOS APP DOES IT: pinch, double-tap / double-click or
// the scroll wheel zooms one photo; while it is zoomed a drag PANS it and the
// pager is locked; back at full size a drag swipes again. The two gestures want
// the same drag, so exactly one of them owns it at a time — the page reports
// its zoom (and a second finger landing, so a pinch is not stolen by the swipe)
// and the pager switches its physics off. A page you move away from snaps back
// to full size, so returning to it never lands you in a locked pager.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'media_actions.dart';
import 'media_page.dart';
import 'mimi_ui.dart';

class PhotoPager extends StatefulWidget {
  const PhotoPager({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.initialIndex = 0,
    this.controller,
    this.onPageChanged,
    this.inPlace = false,
  });

  /// IN PLACE (owner, Sep 29 2026: a memory tile's preview): a pager inside
  /// another surface rather than a viewer of its own. No zoom – the wheel
  /// scrolls the wall, not the photo – and it never takes the keyboard's
  /// focus just by appearing under a mouse.
  final bool inPlace;

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final int initialIndex;

  /// The caller's own controller, when it already keeps one. Otherwise the
  /// pager makes and owns its own, starting at [initialIndex].
  final PageController? controller;
  final ValueChanged<int>? onPageChanged;

  @override
  State<PhotoPager> createState() => _PhotoPagerState();
}

class _PhotoPagerState extends State<PhotoPager> {
  late final PageController _pages =
      widget.controller ?? PageController(initialPage: widget.initialIndex);
  late int _index = widget.controller?.initialPage ?? widget.initialIndex;
  final FocusNode _focus = FocusNode();

  /// The current page is zoomed, or has two fingers on it: drags belong to
  /// the photo, not the pager.
  bool _locked = false;

  void _setLocked(bool v) {
    if (v != _locked && mounted) setState(() => _locked = v);
  }

  @override
  void dispose() {
    if (widget.controller == null) _pages.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _go(int delta) {
    final next = (_index + delta).clamp(0, widget.itemCount - 1);
    if (next == _index || !_pages.hasClients) return;
    _pages.animateToPage(
      next,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
      _go(1);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _go(-1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final many = widget.itemCount > 1;
    // Buttons only where there is a pointer and room for them; on a device
    // the swipe is the whole control and edge buttons would sit on the photo.
    final wide = MediaQuery.sizeOf(context).width >= 600;

    return Focus(
      focusNode: _focus,
      autofocus: !widget.inPlace,
      onKeyEvent: _onKey,
      child: Stack(
        children: [
          ScrollConfiguration(
            behavior: ScrollConfiguration.of(context).copyWith(
              dragDevices: {
                PointerDeviceKind.touch,
                PointerDeviceKind.mouse,
                PointerDeviceKind.trackpad,
                PointerDeviceKind.stylus,
              },
            ),
            child: PageView.builder(
              controller: _pages,
              itemCount: widget.itemCount,
              // Programmatic moves (‹ ›, arrow keys) still work while locked.
              physics: _locked ? const NeverScrollableScrollPhysics() : null,
              onPageChanged: (i) {
                setState(() {
                  _index = i;
                  _locked = false;
                });
                widget.onPageChanged?.call(i);
              },
              itemBuilder: (context, i) => widget.inPlace
                  ? widget.itemBuilder(context, i)
                  : _ZoomPage(
                      active: i == _index,
                      onLock: (v) {
                        if (i == _index) _setLocked(v);
                      },
                      child: widget.itemBuilder(context, i),
                    ),
            ),
          ),
          if (many && wide && _index > 0)
            _edge(Alignment.centerLeft, Icons.chevron_left, () => _go(-1), 'Previous'),
          if (many && wide && _index < widget.itemCount - 1)
            _edge(Alignment.centerRight, Icons.chevron_right, () => _go(1), 'Next'),
        ],
      ),
    );
  }

  Widget _edge(Alignment at, IconData icon, VoidCallback tap, String tip) {
    return Align(
      alignment: at,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Material(
          color: Colors.black.withValues(alpha: 0.45),
          shape: const CircleBorder(),
          child: IconButton(
            tooltip: tip,
            iconSize: 30,
            color: Colors.white,
            icon: Icon(icon),
            onPressed: tap,
          ),
        ),
      ),
    );
  }
}

/// ONE PAGE, zoomable. Owns its own transform so a zoom belongs to one photo.
class _ZoomPage extends StatefulWidget {
  const _ZoomPage({
    required this.child,
    required this.active,
    required this.onLock,
  });

  final Widget child;

  /// Is this the page on screen. Going inactive resets the zoom.
  final bool active;
  final ValueChanged<bool> onLock;

  @override
  State<_ZoomPage> createState() => _ZoomPageState();
}

class _ZoomPageState extends State<_ZoomPage> with SingleTickerProviderStateMixin {
  static const double _doubleTapScale = 2.5;
  static const double _maxScale = 5;

  final TransformationController _xf = TransformationController();
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  Animation<Matrix4>? _tween;

  Offset _tapAt = Offset.zero;
  int _pointers = 0;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _xf.addListener(_onTransform);
    _anim.addListener(() {
      final t = _tween;
      if (t != null) _xf.value = t.value;
    });
  }

  @override
  void didUpdateWidget(covariant _ZoomPage old) {
    super.didUpdateWidget(old);
    if (old.active && !widget.active) {
      _anim.stop();
      _xf.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    _xf.removeListener(_onTransform);
    _xf.dispose();
    _anim.dispose();
    super.dispose();
  }

  void _onTransform() {
    // A hair above 1 so float noise after a pinch-out does not keep the pager
    // locked on a photo that looks full size.
    final zoomed = _xf.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed != _zoomed) {
      setState(() => _zoomed = zoomed);
      _report();
    }
  }

  void _report() => widget.onLock(_zoomed || _pointers >= 2);

  void _animateTo(Matrix4 end) {
    _tween = Matrix4Tween(begin: _xf.value, end: end)
        .animate(CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic));
    _anim.forward(from: 0);
  }

  void _onDoubleTap() {
    if (_zoomed) {
      _animateTo(Matrix4.identity());
      return;
    }
    // Zoom INTO the point tapped, not the centre: that is what you were
    // trying to look at.
    final p = _tapAt;
    const s = _doubleTapScale;
    _animateTo(Matrix4.identity()
      ..translateByDouble(-p.dx * (s - 1), -p.dy * (s - 1), 0, 1)
      ..scaleByDouble(s, s, 1, 1));
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) {
        _pointers++;
        if (_pointers == 2) _report();
      },
      onPointerUp: (_) => _lift(),
      onPointerCancel: (_) => _lift(),
      child: GestureDetector(
        onDoubleTapDown: (d) => _tapAt = d.localPosition,
        onDoubleTap: _onDoubleTap,
        child: InteractiveViewer(
          transformationController: _xf,
          maxScale: _maxScale,
          // Full size: the drag is the pager's. Zoomed: it pans the photo.
          panEnabled: _zoomed,
          clipBehavior: Clip.hardEdge,
          child: SizedBox.expand(child: widget.child),
        ),
      ),
    );
  }

  void _lift() {
    _pointers = (_pointers - 1).clamp(0, 10);
    if (_pointers < 2) _report();
  }
}

/// A photo set, full screen: black, "2 of 5" up top, the caption under the
/// picture. For surfaces that only hold URLs (and maybe captions) — the
/// PhotoGallery component. Save is on every picture; the heart and the cover
/// are the platform's and only come with [showMediaSet].
Future<void> showPhotoPager(
  BuildContext context, {
  required List<String> urls,
  int initialIndex = 0,
  List<String>? captions,
  bool useRootNavigator = true,
}) {
  final items = <Map<String, dynamic>>[
    for (var i = 0; i < urls.length; i++)
      {
        'url': urls[i],
        'kind': 'image',
        if (captions != null && i < captions.length) 'caption': captions[i],
      },
  ];
  return showMediaSet(
    context,
    items: items,
    initialIndex: initialIndex,
    useRootNavigator: useRootNavigator,
  );
}

/// The event's own photos and videos, full screen (Sep 16 2026): swipe through
/// them, play a clip, like one, make one the cover (hosts), save one or all.
///
/// [items] are `{url, kind, poster?, caption?, id?, likes?, liked?}` and are
/// edited in place by a like, so the caller's list agrees afterwards. [pin] is
/// the current cover's ref; [canPin] draws the cover control.
Future<void> showMediaSet(
  BuildContext context, {
  required List<Map<String, dynamic>> items,
  int initialIndex = 0,
  bool useRootNavigator = true,
  MediaHooks hooks = const MediaHooks(),
  bool canPin = false,
  String pin = '',
}) {
  if (items.isEmpty) return Future.value();
  return Navigator.of(context, rootNavigator: useRootNavigator).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => _PhotoSetScreen(
        items: items,
        hooks: hooks,
        canPin: canPin,
        pin: pin,
        initialIndex: initialIndex.clamp(0, items.length - 1),
      ),
    ),
  );
}

class _PhotoSetScreen extends StatefulWidget {
  const _PhotoSetScreen({
    required this.items,
    required this.initialIndex,
    required this.hooks,
    required this.canPin,
    required this.pin,
  });

  final List<Map<String, dynamic>> items;
  final int initialIndex;
  final MediaHooks hooks;
  final bool canPin;
  final String pin;

  @override
  State<_PhotoSetScreen> createState() => _PhotoSetScreenState();
}

class _PhotoSetScreenState extends State<_PhotoSetScreen> {
  late int _index = widget.initialIndex;
  late String _pin = widget.pin;
  bool _pinning = false;

  Map<String, dynamic> get _item => widget.items[_index];

  String get _caption => (_item['caption']?.toString() ?? '').trim();

  Future<void> _togglePin() async {
    final onPin = widget.hooks.onPin;
    final ref = mediaRef(_item);
    if (onPin == null || ref.isEmpty || _pinning) return;
    setState(() => _pinning = true);
    final result = await onPin(_item, _pin == ref ? '' : ref);
    if (!mounted) return;
    setState(() {
      _pinning = false;
      if (result != null) _pin = result;
    });
    if (result == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("That didn't stick. Try again in a moment.")),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final hooks = widget.hooks;
    final ref = mediaRef(_item);
    final hasHeart = hooks.onLike != null && ref.isNotEmpty;
    final hasCover = widget.canPin && hooks.onPin != null && ref.isNotEmpty;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        title: widget.items.length > 1
            ? Text(
                '${_index + 1} of ${widget.items.length}',
                style: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w500),
              )
            : null,
        actions: [
          MediaSaveMenu(
            onSaveOne: () => saveMedia(context, _item, hooks, number: _index + 1),
            onSaveAll: () => saveAllMedia(context, widget.items, hooks),
            allCount: widget.items.length,
          ),
          // UX-AUDIT-6 M2: anybody can ask the hosts to take down a picture
          // somebody else added – the person in it most of all.
          if (hooks.onReport != null && ref.isNotEmpty && _item['mine'] != true)
            PopupMenuButton<String>(
              key: const ValueKey('photo-more'),
              tooltip: 'More',
              icon: const Icon(Icons.more_vert),
              onSelected: (_) async {
                final gone = await askToTakeDown(context, _item, hooks);
                if (!gone || !mounted) return;
                // The last one gone: just close. Emptying the list first would
                // leave `_item` pointing at nothing for the exit animation.
                if (widget.items.length == 1) {
                  Navigator.of(context).maybePop();
                  return;
                }
                setState(() {
                  widget.items.removeAt(_index);
                  if (_index >= widget.items.length) _index = widget.items.length - 1;
                });
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'report', child: Text('Ask to take this down')),
              ],
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: PhotoPager(
                itemCount: widget.items.length,
                initialIndex: widget.initialIndex,
                onPageChanged: (i) => setState(() => _index = i),
                itemBuilder: (context, i) => MediaPage(item: widget.items[i]),
              ),
            ),
            if (_caption.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 6),
                child: Text(
                  _caption,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: MimiType.body, height: 1.35),
                ),
              ),
            if (hasHeart || hasCover)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
                child: Row(
                  children: [
                    if (hasHeart) MediaHeart(key: ValueKey('heart-$ref'), item: _item, onLike: hooks.onLike!),
                    const Spacer(),
                    if (hasCover) MediaCoverButton(pinned: _pin == ref, onTap: _togglePin),
                  ],
                ),
              )
            else if (_caption.isNotEmpty)
              const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }
}
