// lib/ui/preview_screen.dart
//
// Read-only "look before adding" for templates and public builds. Renders a
// miniapp's AST + a state snapshot with the normal renderer, WITHOUT joining a
// channel or creating a build. Navigation and $local interactions work so the
// user can explore; anything that would mutate shared data prompts them to add
// the app first. A bottom bar adopts the app (clone template / add public build).

import 'dart:async';

import 'package:flutter/material.dart';

import '../renderer/ast_renderer.dart';
import '../renderer/event_context.dart';
import '../renderer/design_tokens.dart';
import '../snackbar_ext.dart';
import '../services/funnel_client.dart';
import '../widgets/centered_content.dart';
import '../widgets/mimi_panel_theme.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/page_artwork.dart';
import '../widgets/house_palette.dart';

class PreviewScreen extends StatefulWidget {
  final Map<String, dynamic> ast;
  final Map<String, dynamic> state;
  final String title;
  final String adoptLabel; // "Add to my pages" | "Use this template"
  /// Returns whether the event was actually adopted. FALSE means the host
  /// backed out of a step that came after the tap — the gallery's details
  /// step — which is a change of mind about the details, not about the
  /// template, so the preview stays open behind it.
  final Future<bool> Function() onAdopt;

  /// Artwork, ground and title in the same wire format as the live event.
  final Map<String, dynamic>? event;

  /// CREATE-PLAN §11 — THE COLUMN BESIDE THE OCCASION, on a desktop-width
  /// window only.
  ///
  /// The preview drew the page full-bleed, which is not the shape a cloned
  /// event has on a desktop: there it is a PANEL with its own column beside
  /// it. So a preview that fills the window is telling the host the wrong
  /// thing about the one question a preview exists to answer.
  ///
  /// Framed, the right column holds the details form — the slot the DESK takes
  /// the moment this becomes an event — so the page is sized truthfully AND
  /// the questions are answered next to what they are about. The pane owns the
  /// adopt action when it is up; below the breakpoint nothing changes and
  /// [onAdopt] is still the way in.
  final Widget? sidePane;

  /// CREATE-PLAN §12 — THE PANE'S ANSWERS, LIVE.
  ///
  /// `{details, build}` as the form beside this page currently has them. The
  /// preview resolves them into `$context.event` and the page shows them
  /// immediately, because after the masthead rebind a page BINDS the event's
  /// day, venue and address instead of seeding them — so nothing here rewrites
  /// the tree, it only tells it what it is looking at.
  ///
  /// Null on every other preview (a public build, and every narrow window),
  /// which resolves exactly as it did before: no `event` key at all.
  final ValueNotifier<Map<String, dynamic>>? liveFacts;

  /// THE TEMPLATE ROUTE WITHOUT A FORM (owner, Sep 26 2026). On a desktop-
  /// width window the page still stands in its event frame, and the column
  /// beside it – where the desk will be – says what happens next and holds
  /// the ONE button: the event opens in Make it yours, where the name, the
  /// day and the rest are set on the real thing. Null (and every narrow
  /// window) keeps the button under the page.
  final String? adoptNote;

  const PreviewScreen({
    super.key,
    required this.ast,
    required this.state,
    required this.title,
    required this.adoptLabel,
    required this.onAdopt,
    this.event,
    this.sidePane,
    this.liveFacts,
    this.adoptNote,
  });

  @override
  State<PreviewScreen> createState() => _PreviewScreenState();
}

class _PreviewScreenState extends State<PreviewScreen> {
  // Local, ephemeral state — drives screen navigation and $local interactions
  // during the preview. Never persisted; thrown away when the sheet closes.
  final Map<String, dynamic> _local = {};

  /// CREATE-PLAN §12 — the pane's answers as this page last drew them, and the
  /// timer that keeps a typed venue from rebuilding the tree per character.
  Map<String, dynamic> _live = const {};
  Timer? _liveDebounce;

  /// CREATE-PLAN §13 — THE NAME GOES IN THE BAR, because that is the only
  /// place an event's title ever goes.
  ///
  /// I shipped §12 saying the name was "the most visible thing a live preview
  /// can show" and it was exactly backwards: a PAGE never draws the event's
  /// title — the PLATFORM does, in the app bar, the rail card, the share card
  /// and the email subject. Exactly ONE template in 85 binds
  /// `$context.event.title`. So the one field a host reaches for first was the
  /// one field that could not change anything, and the feature read as broken
  /// while working.
  String get _liveTitle {
    final build = _live['build'];
    final typed = build is Map ? '${build['title'] ?? ''}'.trim() : '';
    return typed.isEmpty ? widget.title : typed;
  }

  // 200ms: long enough that a word typed at speed redraws once, short enough
  // that it reads as the page keeping up rather than as the page lagging.
  void _onLive() {
    _liveDebounce?.cancel();
    _liveDebounce = Timer(const Duration(milliseconds: 200), () {
      if (!mounted) return;
      setState(() => _live = widget.liveFacts?.value ?? const {});
    });
  }
  bool _adopting = false;

  /// ONE renderer-ephemeral tier for the whole screen, shared by the body
  /// renderer and the pinned chrome layer. They render as siblings in the Stack
  /// below, so without a shared store a pinned Fab's "opens_modal" could not
  /// reach the Modal in the body. Owned here, so disposed here.
  final EphemeralStore _screenEphemeral = EphemeralStore();

  @override
  void initState() {
    super.initState();
    FunnelClient.instance.screen('template_preview');

    // CREATE-PLAN §12: whatever the form beside this page already holds, plus
    // everything it changes from here on.
    final live = widget.liveFacts;
    if (live != null) {
      _live = live.value;
      live.addListener(_onLive);
    }
  }

  @override
  void dispose() {
    widget.liveFacts?.removeListener(_onLive);
    _liveDebounce?.cancel();
    _screenEphemeral.dispose();
    super.dispose();
  }

  void _onAction(String actionId, dynamic payload) {
    // Per-client $local writes (inputs, and the app-shell nav switching
    // $local.__screen__) are synthetic — not AST actions — so handle them first,
    // else they'd fall through to the "add this app" nudge and nav wouldn't work.
    if (actionId == '__input_update__' && payload is Map) {
      final bind = payload['bind']?.toString();
      if (bind != null && bind.isNotEmpty) {
        setState(() => _local[bind] = payload['value']);
      }
      return;
    }

    final action = widget.ast['actions']?[actionId];
    final type = action is Map ? action['type'] : null;

    // Navigation + local-only interactions work so the user can explore.
    if (type == 'navigate') {
      final screen = action['screen']?.toString();
      if (screen != null && screen.isNotEmpty) {
        setState(() {
          _local['__screen__'] = screen;
          _local['__screen_params__'] =
              action['params'] is Map ? Map<String, dynamic>.from(action['params']) : {};
        });
      }
      return;
    }
    if (type == 'set_local_fields') {
      final nav = action['then_navigate'];
      if (nav is String && nav.isNotEmpty) {
        setState(() => _local['__screen__'] = nav);
      }
      return;
    }
    if (type == 'update_state') {
      final target = action['target']?.toString() ?? '';
      if (target.startsWith(r'$local.')) {
        setState(() => _local[target.replaceFirst(r'$local.', '')] = action['value_source']);
        return;
      }
    }

    // Anything that would change shared data: nudge to add.
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBarCapped(
        SnackBar(
          content: Text('Add this event to ${widget.adoptLabel.toLowerCase()} and make changes'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _adopt() async {
    setState(() => _adopting = true);
    try {
      final adopted = await widget.onAdopt();
      if (!mounted) return;
      if (adopted) {
        Navigator.of(context).pop();
      } else {
        setState(() => _adopting = false);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _adopting = false);
      ScaffoldMessenger.of(context).showSnackBarCapped(
        SnackBar(content: Text(e.toString()), backgroundColor: Colors.red),
      );
    }
  }

  /// The bar, capped and inset to the same column as the body — otherwise a
  /// 2,000pt window gets a full-width bar over a 1,250pt frame, which is the
  /// mismatch the event page's own `_framedBar` exists to avoid.
  PreferredSizeWidget _framedBar(bool framed, AppBar bar) {
    if (!framed) return bar;

    return PreferredSize(
      preferredSize: bar.preferredSize,
      child: CenteredContent(
        maxWidth: kChromeMaxWidth,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: kChromeHorizontalPadding - 16,
          ),
          child: bar,
        ),
      ),
    );
  }

  /// The column beside a framed template: what happens next, and the way in.
  Widget _adoptPane(DesignTokens tokens) => MimiPanelTheme(
        child: Container(
          decoration: BoxDecoration(
            color: context.house.ground,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: context.house.hairline),
          ),
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Make it yours',
                style: TextStyle(fontSize: MimiType.lead, fontWeight: FontWeight.w800, color: context.house.text),
              ),
              const SizedBox(height: 6),
              Text(
                widget.adoptNote ?? '',
                style: TextStyle(fontSize: MimiType.rowLine, height: 1.45, color: context.house.muted),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _adopting ? null : _adopt,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  textStyle: const TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700),
                ),
                icon: _adopting
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.check_rounded, size: 17),
                label: Text(widget.adoptLabel),
              ),
            ],
          ),
        ),
      );

  /// THE EVENT'S OWN FRAME, borrowed exactly: the page as a rounded panel on
  /// the platform's ground, and one column beside it. What goes in that column
  /// here is the details form; what goes in it afterwards is the desk.
  Widget _frame(bool framed, DesignTokens tokens, Widget page) {
    if (!framed) return page;

    return CenteredContent(
      maxWidth: kChromeMaxWidth,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          kChromeHorizontalPadding,
          0,
          kChromeHorizontalPadding,
          16,
        ),
        child: FrameSplit(
          main: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: tokens.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: page,
          ),
          side: widget.sidePane ?? _adoptPane(tokens),
        ),
      ),
    );
  }

  // THE EVENT WALL (HOUSE-PALETTE-PLAN): everything in here, and every
  // route opened from here, is inside the event – the house's dark mode
  // never reaches it.
  @override
  Widget build(BuildContext context) => EventWallScope(child: Builder(builder: _buildEvent));

  Widget _buildEvent(BuildContext context) {
    final astTheme = widget.ast['theme'] as Map<String, dynamic>?;
    final brightness = eventBrightness(context, astTheme, widget.event);
    final tokens = DesignTokens.fromThemeBlock(astTheme, brightness);

    final merged = <String, dynamic>{
      ...widget.state,
      r'$state': widget.state,
      r'$local': _local,
      // CREATE-PLAN §12: the organizer's declared facts, built by the ONE
      // builder both engines use (`eventContextFrom`) out of whatever the form
      // beside this page has so far. Absent entirely when there is no form,
      // which is byte-for-byte the context every preview had before.
      r'$context': <String, dynamic>{
        'preview': true,
        if (widget.liveFacts != null)
          'event': eventContextFrom(
            details: _live['details'] is Map
                ? Map<String, dynamic>.from(_live['details'] as Map)
                : const {},
            build: _live['build'] is Map
                ? Map<String, dynamic>.from(_live['build'] as Map)
                : const {},
            ast: widget.ast,
          ),
      },
    };

    // Pinned app-shell nav (top-level ast['nav']): left rail on wide, bottom bar
    // on narrow. Null when the app declares no nav.
    final navWide = MediaQuery.of(context).size.width >= kWideBreakpoint;
    final pinnedNav = buildPinnedNav(
      ast: widget.ast,
      state: merged,
      tokens: tokens,
      onAction: _onAction,
      rail: navWide,
    );

    // CREATE-PLAN §11: the same test the event page uses for its own panes, so
    // a preview and the event it becomes agree about when there is room.
    final size = MediaQuery.sizeOf(context);
    final framed = (widget.sidePane != null || widget.adoptNote != null) &&
        size.width >= kEventPanesBreakpoint &&
        size.height >= kEventPanesMinHeight;

    return Theme(
      data: ThemeData(
        useMaterial3: true,
        colorScheme:
            ColorScheme.fromSeed(seedColor: tokens.accent, brightness: brightness),
      ),
      child: Scaffold(
        // THE PLATFORM'S GROUND OUTSIDE THE PANEL, the event's own inside it —
        // the whole trick the event page's frame turns on, and the reason a
        // panelled preview reads as an event rather than as a window.
        backgroundColor: framed ? context.house.ground : null,
        appBar: _framedBar(framed, AppBar(
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: Text(_liveTitle, overflow: TextOverflow.ellipsis)),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const Text('Preview',
                    style: TextStyle(fontSize: MimiType.micro, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        )),
        body: _frame(framed, tokens, wrapWithPinnedNav(
          PageArtwork(
          event: widget.event,
          tokens: tokens,
          theme: astTheme,
          children: [
            Positioned.fill(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AstRenderer(
                      ast: widget.ast,
                      state: merged,
                      tokens: tokens,
                      onAction: _onAction,
                      ephemeral: _screenEphemeral,
                    ),
                    // Room for a pinned StickyBar (see AstChrome below).
                    if (astHasStickyBar(widget.ast, merged))
                      const SizedBox(height: 96),
                  ],
                ),
              ),
            ),
            // Pinned app chrome (StickyBar / Fab), fixed above the body.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: AstChrome(
                ast: widget.ast,
                state: merged,
                tokens: tokens,
                onAction: _onAction,
                ephemeral: _screenEphemeral,
              ),
            ),
          ],
        ),
        pinnedNav,
        rail: navWide,
        )),
        // THE PANE OWNS THE ACTION WHEN IT IS UP. Two "Use this template"
        // buttons on one screen is a question about the interface rather than
        // about the occasion — the same rule the create page's one-button
        // footer follows.
        bottomNavigationBar: framed ? null : SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: FilledButton(
              onPressed: _adopting ? null : _adopt,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                backgroundColor: tokens.accent,
              ),
              child: _adopting
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : Text(widget.adoptLabel),
            ),
          ),
        ),
      ),
    );
  }
}
